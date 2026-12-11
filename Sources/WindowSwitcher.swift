// The window switcher: hold the modifier, tap the key to step through every window on every
// Space, let go to jump to the selected one. Shows each window by itself, so three Chrome windows
// are three rows, grouped by the Space they're on.

import AppKit
import SwiftUI

final class WindowSwitcherModel: ObservableObject {
    @Published var groups: [WindowGroup] = []
    @Published var selected: CGWindowID?
    /// Each row's frame in the panel, top-left origin, as last laid out (scrolling moves them).
    var rowFrames: [CGWindowID: CGRect] = [:]

    var windows: [AppWindow] { groups.flatMap(\.windows) }
}

/// Main thread only. `AppDelegate.handle` feeds it keys from the event tap while it's open; the
/// mouse comes through a tap of its own that exists only while the panel is up.
final class WindowSwitcher {
    let model = WindowSwitcherModel()
    /// Switches the display under the pointer to Space number N instantly, then calls back.
    var goToSpace: (Int, @escaping () -> Void) -> Void = { _, done in done() }
    private(set) var isOpen = false

    private var trigger: Combo?
    private var displays: [SpaceSnapshot] = []
    private var panel: NSPanel?
    private var opening = 0   // tells a delayed show which opening it belongs to
    private var mouseTap: CFMachPort?
    private var mouseSource: CFRunLoopSource?
    private var swallowMouseUp = false
    /// Window ids, most recently used first: what a quick ⌥Tab flips between.
    private var recent: [CGWindowID] = []

    private let width: CGFloat = 580
    private let rowHeight: CGFloat = 44
    private let headerHeight: CGFloat = 28

    /// Opens with the previous window selected (the one after the front window), or the last one
    /// when going backwards. A quick tap-and-release switches without the panel ever showing.
    func open(trigger: Combo, backwards: Bool) {
        displays = Spaces.allSnapshots()
        let all = Windows.all(displays: displays)
        let windows = Windows.withKnownDetails(all, displays: displays)
        guard !windows.isEmpty else { return }
        self.trigger = trigger
        isOpen = true
        noteFocusedWindow()
        update(windows)
        let here = cycle
        model.selected = here.isEmpty ? nil : here[backwards ? here.count - 1 : min(1, here.count - 1)].id
        opening += 1
        let this = opening
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.isOpen, self.opening == this else { return }
            self.showPanel()
        }
        Windows.resolve(all) { [weak self] in
            guard let self, self.isOpen, self.opening == this else { return }
            self.update(Windows.withKnownDetails(all, displays: self.displays))
        }
    }

    /// A key pressed while open. Every key is swallowed so the app underneath doesn't get it.
    func key(_ keyCode: UInt16, flags: CGEventFlags) {
        if keyCode == trigger?.keyCode || keyCode == 48 {      // the trigger key, or Tab
            move(flags.contains(.maskShift) ? -1 : 1)
            return
        }
        switch keyCode {
        case 123, 126: move(-1)                                // ← ↑
        case 124, 125: move(1)                                 // → ↓
        case 36, 76, 49: choose()                              // Return, keypad Enter, Space
        case 53: cancel()                                      // Esc
        case 13: closeSelected()                               // W
        default: break
        }
    }

    /// Letting go of any of the trigger's modifiers picks the selected window. A trigger without
    /// modifiers stays open until Return, a click or Esc.
    func modifiersChanged(_ flags: CGEventFlags) {
        guard let trigger, trigger.modifiers != 0 else { return }
        let held = CGEventFlags(rawValue: trigger.modifiers)
        if !flags.intersection(relevantModifiers).isSuperset(of: held) { choose() }
    }

    func cancel() {
        isOpen = false
        panel?.orderOut(nil)
        // Not from inside the mouse tap's own callback, and not if a click still has its release to come.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isOpen, !self.swallowMouseUp else { return }
            self.stopMouseTap()
        }
    }

    // MARK: Mouse

    /// Moving the pointer over a row selects it; a pointer that's just resting where the panel
    /// opened doesn't, since only real movement gets here.
    private func mouseMoved(to location: CGPoint) {
        if let id = row(at: location), id != model.selected { model.selected = id }
    }

    /// A click on a row picks it, anywhere else on the panel does nothing, and outside it closes
    /// the panel and goes through to whatever was clicked. Returns whether to swallow the click.
    private func mouseDown(at location: CGPoint) -> Bool {
        guard isOpen, let panel, panel.isVisible else { return false }
        guard panel.frame.contains(cocoaPoint(location)) else { cancel(); return false }
        if let id = row(at: location) {
            model.selected = id
            swallowMouseUp = true
            choose()
        }
        return true
    }

    private func row(at location: CGPoint) -> CGWindowID? {
        guard let panel, panel.isVisible, let content = panel.contentView else { return nil }
        let inWindow = panel.convertPoint(fromScreen: cocoaPoint(location))
        let point = CGPoint(x: inWindow.x, y: content.bounds.height - inWindow.y)   // top-left, as SwiftUI lays out
        guard content.bounds.contains(inWindow) else { return nil }
        return model.rowFrames.first { $0.value.contains(point) }?.key
    }

    /// Event-tap locations start at the top left of the main screen; AppKit's at the bottom left.
    private func cocoaPoint(_ location: CGPoint) -> NSPoint {
        NSPoint(x: location.x, y: (NSScreen.screens.first?.frame.height ?? 0) - location.y)
    }

    private func startMouseTap() {
        guard mouseTap == nil else { return }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged]
        let mask = types.reduce(CGEventMask(0)) { $0 | CGEventMask(1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: { _, type, event, info in
            let switcher = Unmanaged<WindowSwitcher>.fromOpaque(info!).takeUnretainedValue()
            return switcher.handleMouse(type, event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            log("window switcher: mouse tap creation FAILED")
            return
        }
        mouseTap = port
        mouseSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), mouseSource, .commonModes)
    }

    private func stopMouseTap() {
        guard let mouseTap else { return }
        CGEvent.tapEnable(tap: mouseTap, enable: false)
        if let mouseSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), mouseSource, .commonModes) }
        CFMachPortInvalidate(mouseTap)
        self.mouseTap = nil
        mouseSource = nil
    }

    /// Returns whether to swallow the event.
    private func handleMouse(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let mouseTap { CGEvent.tapEnable(tap: mouseTap, enable: true) }
            return false
        case .mouseMoved, .leftMouseDragged:
            if isOpen { mouseMoved(to: event.location) }
            return false
        case .leftMouseDown:
            return mouseDown(at: event.location)
        case .leftMouseUp:
            guard swallowMouseUp else { return false }
            swallowMouseUp = false
            if !isOpen { DispatchQueue.main.async { [weak self] in if self?.isOpen == false { self?.stopMouseTap() } } }
            return true
        default:
            return false
        }
    }

    /// Records the window you're in as the most recent. Called on opening and whenever another
    /// app comes to the front, since the window order macOS reports doesn't follow use reliably.
    func noteFocusedWindow() {
        if let id = Windows.focusedWindowID() { noteUsed(id) }
    }

    private func noteUsed(_ id: CGWindowID) {
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        if recent.count > 200 { recent.removeLast(recent.count - 200) }
    }

    /// The keyboard only cycles through the Space you're on; windows on other Spaces are for the mouse.
    private var cycle: [AppWindow] {
        guard let current = displays.first?.current.id else { return [] }
        return model.groups.first { $0.id == "\(current)" }?.windows ?? []
    }

    /// From a window the mouse picked on another Space, forward starts at the top and back at the bottom.
    private func move(_ step: Int) {
        let here = cycle
        guard !here.isEmpty else { return }
        guard let index = here.firstIndex(where: { $0.id == model.selected }) else {
            model.selected = (step > 0 ? here.first : here.last)?.id
            return
        }
        model.selected = here[(index + step + here.count) % here.count].id
    }

    private func choose() {
        guard isOpen else { return }
        let window = model.windows.first { $0.id == model.selected }
        cancel()
        guard let window else { return }
        log("window switcher: \(window.appName) window \(window.id)")
        noteUsed(window.id)
        // On another Space of this display: go there instantly first, so macOS doesn't slide there.
        if let display = displays.first, let space = window.spaceID, space != display.current.id,
           let index = display.index(of: space) {
            goToSpace(display.spaces[index].number) { Windows.focus(window) }
        } else {
            Windows.focus(window)
        }
    }

    private func closeSelected() {
        guard let window = model.windows.first(where: { $0.id == model.selected }) else { return }
        log("window switcher: closing \(window.appName) window \(window.id)")
        Windows.close(window)
        update(model.windows.filter { $0.id != window.id })
    }

    /// New contents, keeping the selection (or its position, when that window is gone).
    private func update(_ windows: [AppWindow]) {
        let oldIndex = cycle.firstIndex { $0.id == model.selected } ?? 0
        model.groups = Windows.group(windows, displays: displays).map { group in
            var group = group
            group.windows = Windows.byRecency(group.windows, recent: recent)
            return group
        }
        let flat = model.windows
        guard !flat.isEmpty else { cancel(); return }
        if let selected = model.selected, !flat.contains(where: { $0.id == selected }) {
            let here = cycle
            model.selected = here.isEmpty ? nil : here[min(oldIndex, here.count - 1)].id
        }
        if panel?.isVisible == true { layoutPanel() }
    }

    private func showPanel() {
        if panel == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            panel.level = .popUpMenu
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            panel.contentView = NSHostingView(rootView: WindowSwitcherView(model: model, rowHeight: rowHeight, headerHeight: headerHeight))
            self.panel = panel
        }
        layoutPanel()
        panel?.orderFrontRegardless()
        startMouseTap()
    }

    /// Centred on the screen under the pointer, tall enough for every row up to 70% of the screen.
    private func layoutPanel() {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let content = CGFloat(model.windows.count) * rowHeight + CGFloat(model.groups.count) * headerHeight + 20
        let height = min(content, visible.height * 0.7)
        panel?.setFrame(NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2 + visible.height * 0.05,
                               width: width, height: height), display: true)
    }
}

// MARK: - View

struct WindowSwitcherView: View {
    @ObservedObject var model: WindowSwitcherModel
    let rowHeight: CGFloat
    let headerHeight: CGFloat

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.groups) { group in
                        Text(group.title.uppercased())
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .frame(height: headerHeight, alignment: .bottomLeading)
                        ForEach(group.windows) { window in
                            WindowRow(window: window, selected: model.selected == window.id, height: rowHeight)
                                .id(window.id)
                                .background(GeometryReader { geometry in
                                    Color.clear.preference(key: RowFrames.self, value: [window.id: geometry.frame(in: .global)])
                                })
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }
            .scrollIndicators(.never)
            .onPreferenceChange(RowFrames.self) { model.rowFrames = $0 }
            .onChange(of: model.selected) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .background(VisualEffectBackground())
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct RowFrames: PreferenceKey {
    static var defaultValue: [CGWindowID: CGRect] = [:]
    static func reduce(value: inout [CGWindowID: CGRect], nextValue: () -> [CGWindowID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct WindowRow: View {
    let window: AppWindow
    let selected: Bool
    let height: CGFloat

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSRunningApplication(processIdentifier: window.pid)?.icon ?? NSImage())
                .resizable()
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(window.title ?? window.appName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if window.title != nil {
                    Text(window.appName)
                        .font(.system(size: 11))
                        .opacity(0.7)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: height)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Color.accentColor : .clear))
        .contentShape(Rectangle())
    }
}

struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
