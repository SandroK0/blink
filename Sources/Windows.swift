// The windows of regular apps on every Space, for the window switcher.
//
// Interface: `Windows.all(displays:)` (fast: CoreGraphics and SkyLight), `Windows.withKnownDetails`
// (titles and filtering from what Accessibility found), `Windows.resolve(_:done:)` (slow: asks each
// app through Accessibility, on a background queue),
// `Windows.focus(_:)` and `Windows.close(_:)`. `Windows.parse` and `Windows.group` are the pure seam
// the tests drive with fixtures.
//
// No Screen Recording: CoreGraphics only names windows for apps allowed to record the screen, so
// titles come from Accessibility. macOS only lists an app's windows on the current Space there, so
// windows on other Spaces are found by asking for the app's accessibility elements by number.

import AppKit
import ApplicationServices

struct AppWindow: Equatable, Identifiable {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    /// nil until Accessibility has named it (or when it can't).
    var title: String?
    /// The Space it's on, the current one for a window on all Spaces. nil when it's on none
    /// (minimized, or hidden by its app) or macOS can't tell.
    let spaceID: UInt64?
    var size: CGSize = .zero
}

/// The windows on one Space, in front-to-back order.
struct WindowGroup: Equatable, Identifiable {
    let id: String
    let title: String
    var windows: [AppWindow]
}

enum Windows {
    // MARK: Pure seam

    /// Normal windows (`Spaces.normalWindowID`) owned by `apps` (pid -> app name), in list order.
    /// A window on several Spaces counts as being on whichever of them is current.
    static func parse(windowList: [[String: Any]], apps: [pid_t: String], currentSpaces: Set<UInt64>,
                      spacesForWindow: (CGWindowID) -> [UInt64]?) -> [AppWindow] {
        windowList.compactMap { entry in
            guard let id = Spaces.normalWindowID(entry),
                  let pid = (entry[kCGWindowOwnerPID as String] as? Int).map(pid_t.init),
                  let name = apps[pid] else { return nil }
            let spaces = spacesForWindow(id)
            let bounds = (entry[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
            return AppWindow(id: id, pid: pid, appName: name, title: nil,
                             spaceID: spaces?.first(where: currentSpaces.contains) ?? spaces?.first,
                             size: bounds?.size ?? .zero)
        }
    }

    /// What Accessibility found out about a window.
    enum Check: Equatable {
        case window(minimized: Bool)   // a real window (standard, dialog or floating)
        case notWindow                 // a panel, a toolbar strip, a popup
        case notFound                  // the app didn't answer for it
    }

    /// Whether the switcher lists it. Windows Accessibility hasn't checked yet, or couldn't find
    /// (some apps don't answer for other Spaces), count if they're on a Space and big enough to
    /// be more than a toolbar strip. A window on no Space only counts once it's known minimized.
    static func isListed(_ window: AppWindow, _ check: Check?, onCurrentSpace: Bool) -> Bool {
        switch check {
        case .window(let minimized): return window.spaceID != nil || minimized
        case .notWindow: return false
        case .notFound: return !onCurrentSpace && window.spaceID != nil && looksLikeWindow(window)
        case nil: return window.spaceID != nil && looksLikeWindow(window)
        }
    }

    /// Most recently used first (`recent` holds window ids, newest first); windows it doesn't know
    /// keep their order, after the ones it does.
    static func byRecency(_ windows: [AppWindow], recent: [CGWindowID]) -> [AppWindow] {
        var rank: [CGWindowID: Int] = [:]
        for (index, id) in recent.enumerated() where rank[id] == nil { rank[id] = index }
        return windows.enumerated()
            .sorted { (rank[$0.element.id] ?? Int.max, $0.offset) < (rank[$1.element.id] ?? Int.max, $1.offset) }
            .map(\.element)
    }

    private static func looksLikeWindow(_ window: AppWindow) -> Bool {
        window.size.width >= 200 && window.size.height >= 120
    }

    /// The Space you're on first ("This Space"), then the other Spaces of that display in Mission
    /// Control order, then other displays' Spaces, then windows macOS couldn't place. `displays`
    /// starts with the display under the pointer, as `Spaces.allSnapshots()` returns them.
    static func group(_ windows: [AppWindow], displays: [SpaceSnapshot]) -> [WindowGroup] {
        var groups: [WindowGroup] = []
        var placed = Set<CGWindowID>()
        func add(_ id: String, _ title: String, _ members: [AppWindow]) {
            let fresh = members.filter { !placed.contains($0.id) }
            guard !fresh.isEmpty else { return }
            placed.formUnion(fresh.map(\.id))
            groups.append(WindowGroup(id: id, title: title, windows: fresh))
        }
        for (index, display) in displays.enumerated() {
            let suffix = index == 0 ? "" : " · other display"
            let ordered = index == 0 ? [display.current] + display.spaces.filter { $0.id != display.current.id } : display.spaces
            for space in ordered {
                let title = index == 0 && space.id == display.current.id ? "This Space" : "Space \(space.number)\(suffix)"
                add("\(space.id)", title, windows.filter { $0.spaceID == space.id })
            }
        }
        add("other", groups.isEmpty ? "Windows" : "Other", windows)
        return groups
    }

    // MARK: Listing

    /// Every normal window of the regular apps, junk included and without titles: pass it through
    /// `withKnownDetails` before showing it.
    static func all(displays: [SpaceSnapshot]) -> [AppWindow] {
        let me = ProcessInfo.processInfo.processIdentifier
        let apps = Dictionary(NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != me }
            .map { ($0.processIdentifier, $0.localizedName ?? "App") }, uniquingKeysWith: { first, _ in first })
        guard let raw = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return parse(windowList: raw, apps: apps, currentSpaces: Set(displays.map(\.current.id)),
                     spacesForWindow: Spaces.spaceIDs(ofWindow:))
    }

    /// Titles from what `resolve` found, and only the windows `isListed` keeps (all of them with `keepAll`).
    static func withKnownDetails(_ windows: [AppWindow], displays: [SpaceSnapshot], keepAll: Bool = false) -> [AppWindow] {
        let current = Set(displays.map(\.current.id))
        lock.lock(); defer { lock.unlock() }
        return windows.compactMap { window in
            let onCurrent = window.spaceID.map(current.contains) ?? false
            guard keepAll || isListed(window, checks[window.id], onCurrentSpace: onCurrent) else { return nil }
            var window = window
            window.title = titles[window.id] ?? window.title
            return window
        }
    }

    // MARK: Accessibility

    private static let axQueue = DispatchQueue(label: "blink.windows")
    private static var elements: [CGWindowID: AXUIElement] = [:]   // axQueue only
    private static var unreachable = Set<CGWindowID>()               // axQueue only: searched, not found
    private static var onlyParts = Set<CGWindowID>()                 // axQueue only: found, but never as a window
    private static let lock = NSLock()                               // guards the two below
    private static var titles: [CGWindowID: String] = [:]
    private static var checks: [CGWindowID: Check] = [:]

    /// Finds each window's accessibility element (once per window), then reads every title fresh.
    /// `done` runs on the main queue. An app that doesn't answer costs up to its timeout, so this
    /// never runs on the main thread.
    static func resolve(_ windows: [AppWindow], done: @escaping () -> Void) {
        axQueue.async {
            resolveNow(windows)
            DispatchQueue.main.async(execute: done)
        }
    }

    /// `resolve` without the queue hop, for the `--windows` check.
    static func resolveNow(_ windows: [AppWindow]) {
        let present = Set(windows.map(\.id))
        elements = elements.filter { present.contains($0.key) }
        unreachable.formIntersection(present)
        onlyParts.formIntersection(present)
        var found: [CGWindowID: String] = [:]
        var results: [CGWindowID: Check] = [:]
        for (pid, appWindows) in Dictionary(grouping: windows, by: \.pid) {
            // Ones not found before get the cheap retry (their Space may be current now); the
            // search by number only runs when there's a window it hasn't tried.
            var missing = Set(appWindows.map(\.id)).subtracting(elements.keys)
            if !missing.isEmpty {
                findElements(pid: pid, missing: &missing, search: !missing.subtracting(unreachable).isEmpty)
                unreachable.formUnion(missing)
            }
            for window in appWindows {
                guard let element = elements[window.id] else {
                    if unreachable.contains(window.id) { results[window.id] = onlyParts.contains(window.id) ? .notWindow : .notFound }
                    continue
                }
                let subrole = attribute(element, kAXSubroleAttribute) as? String
                guard let subrole, ["AXStandardWindow", "AXDialog", "AXFloatingWindow"].contains(subrole) else {
                    // A slow app may not answer this time; only a clear answer counts against it.
                    if subrole != nil { results[window.id] = .notWindow }
                    continue
                }
                results[window.id] = .window(minimized: attribute(element, kAXMinimizedAttribute) as? Bool ?? false)
                if let title = attribute(element, kAXTitleAttribute) as? String, !title.isEmpty { found[window.id] = title }
            }
        }
        lock.lock()
        titles = titles.filter { present.contains($0.key) }.merging(found) { _, new in new }
        checks = checks.filter { present.contains($0.key) }.merging(results) { _, new in new }
        lock.unlock()
    }

    /// The app's window list covers the current Space. For the rest, ask for the app's elements by
    /// number until every missing window turns up (the same trick other window switchers use).
    private static func findElements(pid: pid_t, missing: inout Set<CGWindowID>, search: Bool = true) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        for element in attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
            if let id = windowID(element), missing.remove(id) != nil { elements[id] = element }
        }
        guard search, !missing.isEmpty, let createWithToken else { return }
        var token = Data(count: 20)
        token.withUnsafeMutableBytes { bytes in
            bytes.storeBytes(of: pid, toByteOffset: 0, as: Int32.self)
            bytes.storeBytes(of: 0x636f636f, toByteOffset: 8, as: Int32.self)   // 'coco'
        }
        // Numbers keep growing while an app runs (Chrome's windows sit past 2000 after a while).
        // About 20 µs each, so the whole range costs under half a second, once per window.
        let deadline = Date().addingTimeInterval(1)
        for number in UInt64(0)..<20_000 where !missing.isEmpty && Date() < deadline {
            token.withUnsafeMutableBytes { $0.storeBytes(of: number, toByteOffset: 12, as: UInt64.self) }
            guard let element = createWithToken(token as CFData)?.takeRetainedValue() else { continue }
            AXUIElementSetMessagingTimeout(element, 0.1)
            // Elements inside a window report its id too: only take the window itself.
            guard let id = windowID(element), missing.contains(id) else { continue }
            if attribute(element, kAXRoleAttribute) as? String == kAXWindowRole as String {
                missing.remove(id)
                elements[id] = element
                onlyParts.remove(id)
            } else {
                onlyParts.insert(id)   // e.g. a popup's contents: if no window turns up, it's not one
            }
        }
    }

    /// What Accessibility knows about a window, for the `--windows` check.
    static func debugInfo(_ id: CGWindowID) -> String {
        axQueue.sync {
            guard let element = elements[id] else { return unreachable.contains(id) ? "AX: not found" : "AX: not searched" }
            let role = attribute(element, kAXRoleAttribute) as? String ?? "?"
            let subrole = attribute(element, kAXSubroleAttribute) as? String ?? "?"
            let minimized = attribute(element, kAXMinimizedAttribute) as? Bool ?? false
            return "AX: \(role)/\(subrole)\(minimized ? " minimized" : "")"
        }
    }

    /// The window you're typing in: the frontmost app's focused window.
    static func focusedWindowID() -> CGWindowID? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.1)
        guard let value = attribute(element, kAXFocusedWindowAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return windowID(value as! AXUIElement)
    }

    /// Brings the window to the front and makes it the one you type in. Switch to its Space first;
    /// macOS would otherwise slide there itself.
    ///
    /// Asking the app through Accessibility alone isn't reliable (Electron apps often ignore it),
    /// so this tells the window server directly, as other window switchers do: bring the app
    /// forward with this window on top, make the window key, then raise it among the app's own.
    static func focus(_ window: AppWindow) {
        axQueue.async {
            if elements[window.id] == nil {
                var missing: Set<CGWindowID> = [window.id]
                findElements(pid: window.pid, missing: &missing)
            }
            let element = elements[window.id]
            if let element { AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            var psn = ProcessSerialNumber()
            if let getProcess, let setFront, getProcess(window.pid, &psn) == noErr {
                _ = setFront(&psn, window.id, 0x200)   // kCPSUserGenerated
                makeKey(window.id, &psn)
            } else {
                let app = AXUIElementCreateApplication(window.pid)
                AXUIElementSetMessagingTimeout(app, 0.5)
                AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            }
            if let element {
                AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            }
        }
    }

    /// The two synthetic events the window server takes as "this window is now key".
    private static func makeKey(_ id: CGWindowID, _ psn: inout ProcessSerialNumber) {
        guard let postEventRecord else { return }
        var bytes = [UInt8](repeating: 0, count: 0xf8)
        bytes[0x04] = 0xf8
        bytes[0x3a] = 0x10
        withUnsafeBytes(of: id) { bytes.replaceSubrange(0x3c..<0x40, with: $0) }
        bytes.replaceSubrange(0x20..<0x30, with: [UInt8](repeating: 0xff, count: 0x10))
        for kind: UInt8 in [0x01, 0x02] {
            bytes[0x08] = kind
            _ = postEventRecord(&psn, &bytes)
        }
    }

    /// Presses the window's close button, as clicking it would (the app may still ask to save).
    static func close(_ window: AppWindow) {
        axQueue.async {
            guard let element = elements[window.id],
                  let button = attribute(element, kAXCloseButtonAttribute),
                  CFGetTypeID(button) == AXUIElementGetTypeID() else { return }
            AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
        }
    }

    // MARK: System access

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func windowID(_ element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard let getWindow, getWindow(element, &id) == .success, id != 0 else { return nil }
        return id
    }

    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias CreateWithToken = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    private static let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
    private static let getWindow: GetWindow? = handle.flatMap { dlsym($0, "_AXUIElementGetWindow") }
        .map { unsafeBitCast($0, to: GetWindow.self) }
    private static let createWithToken: CreateWithToken? = handle.flatMap { dlsym($0, "_AXUIElementCreateWithRemoteToken") }
        .map { unsafeBitCast($0, to: CreateWithToken.self) }

    private typealias GetProcess = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SetFront = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private typealias PostEventRecord = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let getProcess: GetProcess? = handle.flatMap { dlsym($0, "GetProcessForPID") }
        .map { unsafeBitCast($0, to: GetProcess.self) }
    private static let setFront: SetFront? = skyLight.flatMap { dlsym($0, "_SLPSSetFrontProcessWithOptions") }
        .map { unsafeBitCast($0, to: SetFront.self) }
    private static let postEventRecord: PostEventRecord? = skyLight.flatMap { dlsym($0, "SLPSPostEventRecordTo") }
        .map { unsafeBitCast($0, to: PostEventRecord.self) }
}
