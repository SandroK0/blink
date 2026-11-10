// Space Yeeter 3000: instant macOS Space switching on any hotkey. No animation, no Screen Recording.
//
// The instant-switch trick (a synthetic Dock swipe with near-zero travel and a strong fling) is
// adapted from Spacewalk by InsaneArts (MIT License, https://github.com/InsaneArts/Spacewalk),
// which credits the InstantSpaceSwitcher and noswoosh projects for the event field layout.

import AppKit
import ApplicationServices
import ServiceManagement
import SwiftUI

// MARK: - Log (~/Library/Logs/SpaceYeeter.log)

let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/SpaceYeeter.log")
let logQueue = DispatchQueue(label: "spaceyeeter.log")

func log(_ message: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
    logQueue.async {
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: logURL)
        }
    }
}

// MARK: - Key names

let keyCodes: [String: UInt16] = {
    var map: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
        "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35,
        "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
        "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, "0": 29,
        "equal": 24, "minus": 27, "leftbracket": 33, "rightbracket": 30, "quote": 39, "semicolon": 41,
        "backslash": 42, "comma": 43, "slash": 44, "period": 47, "grave": 50, "backtick": 50, "section": 10,
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51,
        "escape": 53, "esc": 53, "forwarddelete": 117, "help": 114,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "kp0": 82, "kp1": 83, "kp2": 84, "kp3": 85, "kp4": 86, "kp5": 87, "kp6": 88, "kp7": 89,
        "kp8": 91, "kp9": 92, "kpenter": 76, "kpplus": 69, "kpminus": 78, "kpmultiply": 67,
        "kpdivide": 75, "kpequals": 81, "kpdecimal": 65, "kpclear": 71,
    ]
    let fKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
    for (i, code) in fKeys.enumerated() { map["f\(i + 1)"] = code }
    return map
}()

let keyNames: [UInt16: String] = {
    var names: [UInt16: String] = [:]
    // Prefer the first/shortest spelling for reverse lookup.
    for (name, code) in keyCodes.sorted(by: { $0.key.count < $1.key.count || ($0.key.count == $1.key.count && $0.key < $1.key) })
    where names[code] == nil { names[code] = name }
    return names
}()

let modifierNames: [String: CGEventFlags] = [
    "cmd": .maskCommand, "command": .maskCommand,
    "alt": .maskAlternate, "opt": .maskAlternate, "option": .maskAlternate,
    "ctrl": .maskControl, "control": .maskControl,
    "shift": .maskShift,
]
let relevantModifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]

struct Combo: Hashable {
    let keyCode: UInt16
    let modifiers: UInt64

    init(keyCode: UInt16, flags: CGEventFlags) {
        self.keyCode = keyCode
        self.modifiers = flags.intersection(relevantModifiers).rawValue
    }

    /// "cmd-alt-1", "f13", "ctrl-keycode:105"
    init?(_ text: String) {
        let parts = text.lowercased().split(separator: "-").map(String.init)
        guard let keyPart = parts.last, !keyPart.isEmpty else { return nil }
        var flags: CGEventFlags = []
        for part in parts.dropLast() {
            guard let flag = modifierNames[part] else { return nil }
            flags.insert(flag)
        }
        if keyPart.hasPrefix("keycode:"), let code = UInt16(keyPart.dropFirst(8)) {
            self.init(keyCode: code, flags: flags)
        } else if let code = keyCodes[keyPart] {
            self.init(keyCode: code, flags: flags)
        } else {
            return nil
        }
    }

    var text: String {
        let flags = CGEventFlags(rawValue: modifiers)
        var parts: [String] = []
        if flags.contains(.maskControl) { parts.append("ctrl") }
        if flags.contains(.maskAlternate) { parts.append("alt") }
        if flags.contains(.maskShift) { parts.append("shift") }
        if flags.contains(.maskCommand) { parts.append("cmd") }
        parts.append(keyNames[keyCode] ?? "keycode:\(keyCode)")
        return parts.joined(separator: "-")
    }

    /// Mac-style label for the UI: "⌃⌥→", "⌘1", "F13".
    var display: String {
        let flags = CGEventFlags(rawValue: modifiers)
        var label = ""
        if flags.contains(.maskControl) { label += "⌃" }
        if flags.contains(.maskAlternate) { label += "⌥" }
        if flags.contains(.maskShift) { label += "⇧" }
        if flags.contains(.maskCommand) { label += "⌘" }
        return label + Combo.keyLabel(keyCode)
    }

    static let keySymbols: [String: String] = [
        "left": "←", "right": "→", "up": "↑", "down": "↓", "enter": "↩", "tab": "⇥", "space": "Space",
        "delete": "⌫", "forwarddelete": "⌦", "esc": "⎋", "home": "↖", "end": "↘", "pageup": "⇞", "pagedown": "⇟",
        "grave": "`", "section": "§", "equal": "=", "minus": "-", "leftbracket": "[", "rightbracket": "]",
        "quote": "'", "semicolon": ";", "backslash": "\\", "comma": ",", "slash": "/", "period": ".",
    ]

    static func keyLabel(_ code: UInt16) -> String {
        guard let name = keyNames[code] else { return "Key \(code)" }
        if let symbol = keySymbols[name] { return symbol }
        if name.hasPrefix("kp") { return "Keypad " + String(name.dropFirst(2)).capitalized }
        if name.count == 1 || (name.first == "f" && Int(name.dropFirst()) != nil) { return name.uppercased() }
        return name.capitalized
    }
}

// MARK: - Config

enum Action: Hashable {
    case index(Int), next, prev, back

    var configText: String {
        switch self {
        case .index(let n): return "\(n)"
        case .next: return "next"
        case .prev: return "prev"
        case .back: return "back"
        }
    }

    init?(_ text: String) {
        switch text.lowercased() {
        case "next": self = .next
        case "prev", "previous": self = .prev
        case "back": self = .back
        default:
            guard let n = Int(text), n >= 1 else { return nil }
            self = .index(n)
        }
    }
}

struct Config {
    var bindings: [Combo: Action] = [:]
    var entries: [(combo: Combo, action: Action)] = []   // file order, duplicates included
    var wrap = true
    var spare = false   // keep one empty Space ready at the end
    var errors: [String] = []

    static let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/spaceyeeter")
    static let url = directory.appendingPathComponent("config")

    static let defaultText = """
    # Space Yeeter 3000 config. One binding per line:   keys = action
    #
    # Keys:     modifiers joined with '-', key last.  e.g.  cmd-1   cmd-alt-right   f13   ctrl-shift-keycode:105
    #           Modifiers: cmd, alt (opt), ctrl, shift. Any key works, with or without modifiers.
    #           Easier: menu bar icon > "Settings…" records keys for you and edits this file.
    # Actions:  a Space number (1, 2, 3 … in Mission Control order), next, prev, back (the Space you came from)
    #
    # Saved changes are picked up automatically.

    wrap = true

    ctrl-alt-1 = 1
    ctrl-alt-2 = 2
    ctrl-alt-3 = 3
    ctrl-alt-4 = 4
    ctrl-alt-5 = 5
    ctrl-alt-6 = 6
    ctrl-alt-7 = 7
    ctrl-alt-8 = 8
    ctrl-alt-9 = 9
    ctrl-alt-left = prev
    ctrl-alt-right = next
    ctrl-alt-tab = back

    """

    /// Where the config lived when the app was called InstaSpace.
    static let oldDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/instaspace")

    static func load() -> Config {
        if !FileManager.default.fileExists(atPath: directory.path), FileManager.default.fileExists(atPath: oldDirectory.path) {
            try? FileManager.default.moveItem(at: oldDirectory, to: directory)
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? defaultText.write(to: url, atomically: true, encoding: .utf8)
        }
        return parse(contentsOf: url)
    }

    static func parse(contentsOf url: URL) -> Config {
        var config = Config()
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            config.errors.append("Can't read \(url.path)")
            return config
        }
        for (number, rawLine) in text.components(separatedBy: .newlines).enumerated() {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
                .map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            if line.isEmpty { continue }
            let sides = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard sides.count == 2 else { config.errors.append("Line \(number + 1): expected 'keys = action'"); continue }
            if sides[0].lowercased() == "wrap" {
                config.wrap = ["true", "yes", "on", "1"].contains(sides[1].lowercased())
                continue
            }
            if sides[0].lowercased() == "spare" {
                config.spare = ["true", "yes", "on", "1"].contains(sides[1].lowercased())
                continue
            }
            guard let combo = Combo(sides[0]) else { config.errors.append("Line \(number + 1): unknown keys '\(sides[0])'"); continue }
            guard let action = Action(sides[1]) else { config.errors.append("Line \(number + 1): unknown action '\(sides[1])'"); continue }
            config.bindings[combo] = action
            config.entries.append((combo, action))
        }
        return config
    }

    /// Rewrites the file from the Settings window. Keeps the comment header; drops hand-written comments.
    static func write(wrap: Bool, spare: Bool, entries: [(combo: Combo, action: Action)]) throws {
        let header = defaultText.components(separatedBy: "\n").prefix { $0.hasPrefix("#") }.joined(separator: "\n")
        var text = header + "\n\nwrap = \(wrap)\nspare = \(spare)\n\n"
        for entry in entries { text += "\(entry.combo.text) = \(entry.action.configText)\n" }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - Reading Spaces (private SkyLight, read-only)

enum SkyLight {
    private static let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias ManagedDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private static let mainConnection = symbol("SLSMainConnectionID", MainConnection.self)
    private static let managedDisplaySpacesFn = symbol("SLSCopyManagedDisplaySpaces", ManagedDisplaySpaces.self)
    static let connection: Int32 = mainConnection?() ?? 0

    static var isAvailable: Bool { mainConnection != nil && managedDisplaySpacesFn != nil }

    /// Ordered Space ids and the current one for the display under the mouse (the Dock acts there).
    static func cursorDisplay() -> (uuid: String, spaces: [UInt64], current: Int)? {
        guard let raw = managedDisplaySpacesFn?(connection)?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let cursorUUID = cursorDisplayUUID()
        guard let dict = raw.first(where: { ($0["Display Identifier"] as? String) == cursorUUID }) ?? raw.first,
              let uuid = dict["Display Identifier"] as? String,
              let list = dict["Spaces"] as? [[String: Any]] else { return nil }
        let ids = list.compactMap { ($0["id64"] as? NSNumber)?.uint64Value }
        guard let currentID = ((dict["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value,
              let current = ids.firstIndex(of: currentID) else { return nil }
        return (uuid, ids, current)
    }

    private static func cursorDisplayUUID() -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(cursorDisplayID())?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    static func cursorDisplayID() -> CGDirectDisplayID {
        guard let location = CGEvent(source: nil)?.location else { return CGMainDisplayID() }
        var id: CGDirectDisplayID = 0
        var count: UInt32 = 0
        CGGetDisplaysWithPoint(location, 1, &id, &count)
        return count == 0 ? CGMainDisplayID() : id
    }

    struct SpaceInfo {
        let id: UInt64
        let isFullscreen: Bool   // a full-screen app's own Space
    }

    /// Like cursorDisplay(), but says which Spaces are full-screen apps.
    static func cursorDisplaySpaces() -> (spaces: [SpaceInfo], current: Int)? {
        guard let raw = managedDisplaySpacesFn?(connection)?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let cursorUUID = cursorDisplayUUID()
        guard let dict = raw.first(where: { ($0["Display Identifier"] as? String) == cursorUUID }) ?? raw.first,
              let list = dict["Spaces"] as? [[String: Any]] else { return nil }
        let spaces = list.compactMap { entry -> SpaceInfo? in
            guard let id = (entry["id64"] as? NSNumber)?.uint64Value else { return nil }
            return SpaceInfo(id: id, isFullscreen: (entry["type"] as? NSNumber)?.intValue == 4)
        }
        guard let currentID = ((dict["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value,
              let current = spaces.firstIndex(where: { $0.id == currentID }) else { return nil }
        return (spaces, current)
    }

    private typealias SpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private static let spacesForWindowsFn = symbol("SLSCopySpacesForWindows", SpacesForWindows.self)

    /// Ids of Spaces that hold at least one normal window (window bounds need no Screen Recording).
    /// nil when it can't tell, so callers never treat an unknown Space as empty.
    static func occupiedSpaces() -> Set<UInt64>? {
        guard let spacesFor = spacesForWindowsFn,
              let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        var occupied = Set<UInt64>()
        for entry in info {
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  (entry[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                  let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.width >= 60, rect.height >= 40,
                  let spaces = spacesFor(connection, 0x7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [NSNumber]
            else { continue }
            occupied.formUnion(spaces.map(\.uint64Value))
        }
        return occupied
    }
}

// MARK: - Adding and removing Spaces (drives Mission Control's own buttons via Accessibility)

/// macOS has no API for this. Mission Control's Spaces bar has an "add desktop" button and a remove
/// action on each desktop, reachable through the Dock's accessibility tree, so: open Mission Control,
/// press, close. It shows Mission Control for about half a second.
enum MissionControl {
    private static let queue = DispatchQueue(label: "spaceyeeter.missioncontrol")
    /// Main thread only.
    private(set) static var busy = false

    static func addSpace(done: @escaping (Bool) -> Void = { _ in }) {
        run("add", act: { bar in
            guard let button = children(bar).first(where: { identifier($0) == "mc.spaces.add" }) else { return false }
            return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
        }, check: { before, after in after == before + 1 }, completion: done)
    }

    static func removeSpace(id: UInt64, done: @escaping (Bool) -> Void = { _ in }) {
        run("remove", act: { bar in
            guard let index = SkyLight.cursorDisplaySpaces()?.spaces.firstIndex(where: { $0.id == id }),
                  let list = children(bar).first(where: { identifier($0) == "mc.spaces.list" }) else { return false }
            let items = children(list)
            guard index < items.count else { return false }
            return AXUIElementPerformAction(items[index], "AXRemoveDesktop" as CFString) == .success
        }, check: { before, after in after == before - 1 }, completion: done)
    }

    private static func run(_ what: String, act: @escaping (AXUIElement) -> Bool,
                            check: @escaping (Int, Int) -> Bool, completion: @escaping (Bool) -> Void) {
        guard !busy else { log("mission control: busy, skipped \(what)"); completion(false); return }
        guard AXIsProcessTrusted() else { log("mission control: no Accessibility, skipped \(what)"); completion(false); return }
        busy = true
        let displayID = SkyLight.cursorDisplayID()
        queue.async {
            let before = SkyLight.cursorDisplaySpaces()?.spaces.count ?? 0
            let start = Date()
            func ms() -> Int { Int(Date().timeIntervalSince(start) * 1000) }
            var acted = false
            toggle()
            var phases = ""
            if let bar = spacesBar(displayID: displayID) {
                phases += "open \(ms()) ms"
                acted = act(bar)
                if acted { usleep(1_000) }   // the Dock registers the press almost at once
                phases += ", pressed \(ms()) ms"
            } else {
                log("mission control: Spaces bar not found. Dock tree:\n" + dump())
            }
            close()
            phases += ", closed \(ms()) ms"
            var after = before
            for _ in 0..<20 {   // the Space list updates once Mission Control has closed
                after = SkyLight.cursorDisplaySpaces()?.spaces.count ?? before
                if check(before, after) { break }
                usleep(25_000)
            }
            let ok = acted && check(before, after)
            log("mission control: \(what) \(ok ? "done" : "FAILED") in \(ms()) ms (\(phases)), Spaces \(before) -> \(after)")
            DispatchQueue.main.async { busy = false; completion(ok) }
        }
    }

    private typealias DockNotify = @convention(c) (CFString, Int32) -> Void
    private static let dockNotify: DockNotify? = {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let pointer = dlsym(handle, "CoreDockSendNotification") else { return nil }
        return unsafeBitCast(pointer, to: DockNotify.self)
    }()

    /// Shows Mission Control, or hides it when shown. Asks the Dock directly; launching the
    /// Mission Control app does the same but costs a process launch each time.
    private static func toggle() {
        if let dockNotify {
            dockNotify("com.apple.expose.awake" as CFString, 0)
            return
        }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-a", "Mission Control"]
        try? open.run()
        open.waitUntilExit()
    }

    private static func close() {
        guard isOpen else { return }
        toggle()
        for _ in 0..<40 where isOpen { usleep(15_000) }
        if isOpen {   // last resort: Escape
            for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap) }
        }
    }

    private static var dock: AXUIElement? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
            .map { AXUIElementCreateApplication($0.processIdentifier) }
    }

    private static var isOpen: Bool {
        guard let dock else { return false }
        return children(dock).contains { identifier($0) == "mc" }
    }

    /// The Spaces bar for the given display, once Mission Control is up.
    private static func spacesBar(displayID: CGDirectDisplayID) -> AXUIElement? {
        guard let dock else { return nil }
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if let mc = children(dock).first(where: { identifier($0) == "mc" }) {
                let displays = children(mc).filter { identifier($0) == "mc.display" }
                let display = displays.first { onDisplay($0, displayID) } ?? (displays.count == 1 ? displays.first : nil)
                if let display, let bar = children(display).first(where: { identifier($0) == "mc.spaces" }) { return bar }
            }
            usleep(15_000)
        }
        return nil
    }

    private static func onDisplay(_ element: AXUIElement, _ displayID: CGDirectDisplayID) -> Bool {
        if let id = attribute(element, "AXDisplayID") as? NSNumber { return id.uint32Value == displayID }
        guard let value = attribute(element, kAXPositionAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return false }
        var point = CGPoint.zero
        AXValueGetValue(value as! AXValue, .cgPoint, &point)
        return CGDisplayBounds(displayID).contains(point.applying(CGAffineTransform(translationX: 1, y: 1)))
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    private static func identifier(_ element: AXUIElement) -> String? {
        attribute(element, kAXIdentifierAttribute) as? String
    }

    /// For the log when the layout isn't what we expect (a macOS update may move things).
    private static func dump() -> String {
        guard let dock else { return "(no Dock)" }
        var lines: [String] = []
        func walk(_ element: AXUIElement, _ depth: Int) {
            guard depth < 5, lines.count < 80 else { return }
            let role = attribute(element, kAXRoleAttribute) as? String ?? "?"
            lines.append(String(repeating: "  ", count: depth) + "\(role) \(identifier(element) ?? "-")")
            for child in children(element) { walk(child, depth + 1) }
        }
        walk(dock, 0)
        return lines.joined(separator: "\n")
    }
}

// MARK: - Spaces strip in the menu

/// One tile per Space: click to go there, hover for × to remove it, + adds one at the end.
/// A small bar marks Spaces that have windows.
final class SpacesStripView: NSView {
    struct Tile {
        let id: UInt64
        let number: Int
        let isCurrent: Bool
        let occupied: Bool
        let removable: Bool
    }

    var tiles: [Tile] = [] { didSet { resize(); needsDisplay = true } }
    var onSelect: (Int) -> Void = { _ in }
    var onAdd: () -> Void = {}
    var onRemove: (Tile) -> Void = { _ in }

    private var hovered: Int?   // tile index; tiles.count is the + button
    private let gap: CGFloat = 8
    private let insets = NSEdgeInsets(top: 10, left: 14, bottom: 8, right: 14)
    private var tileSize: NSSize { tiles.count > 9 ? NSSize(width: 32, height: 24) : NSSize(width: 40, height: 28) }

    init() { super.init(frame: NSRect(x: 0, y: 0, width: 240, height: 46)) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private func resize() {
        let slots = CGFloat(tiles.count + 1)
        let width = insets.left + slots * tileSize.width + (slots - 1) * gap + insets.right
        setFrameSize(NSSize(width: max(width, 240), height: insets.top + tileSize.height + insets.bottom))
    }

    private func rect(_ index: Int) -> NSRect {
        NSRect(x: insets.left + CGFloat(index) * (tileSize.width + gap), y: insets.top, width: tileSize.width, height: tileSize.height)
    }
    private func removeRect(_ index: Int) -> NSRect {
        let tile = rect(index)
        return NSRect(x: tile.minX - 6, y: tile.minY - 6, width: 15, height: 15)
    }
    private func slot(at point: NSPoint) -> Int? {
        (0...tiles.count).first { rect($0).insetBy(dx: -gap / 2, dy: -8).contains(point) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) { setHovered(slot(at: convert(event.locationInWindow, from: nil))) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { setHovered(nil) }
    private func setHovered(_ index: Int?) {
        guard index != hovered else { return }
        hovered = index
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = slot(at: point) else { return }
        let action: () -> Void
        if index == tiles.count {
            action = onAdd
        } else if tiles[index].removable, removeRect(index).insetBy(dx: -3, dy: -3).contains(point) {
            let tile = tiles[index]
            action = { [weak self] in self?.onRemove(tile) }
        } else {
            let number = tiles[index].number
            action = { [weak self] in self?.onSelect(number) }
        }
        enclosingMenuItem?.menu?.cancelTracking()
        DispatchQueue.main.async(execute: action)
    }

    override func draw(_ dirtyRect: NSRect) {
        let accent = NSColor.controlAccentColor
        for (index, tile) in tiles.enumerated() {
            let frame = rect(index)
            let shape = NSBezierPath(roundedRect: frame.insetBy(dx: 0.75, dy: 0.75), xRadius: 6, yRadius: 6)
            if hovered == index { NSColor.quaternaryLabelColor.setFill(); shape.fill() }
            (tile.isCurrent ? accent : NSColor.tertiaryLabelColor).setStroke()
            shape.lineWidth = 1.5
            shape.stroke()

            let label = NSAttributedString(string: "\(tile.number)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: tileSize.height > 24 ? 12 : 11, weight: .medium),
                .foregroundColor: tile.isCurrent ? accent : NSColor.secondaryLabelColor,
            ])
            let size = label.size()
            label.draw(at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2 - (tile.occupied ? 2 : 0)))

            if tile.occupied {
                let bar = NSRect(x: frame.midX - 7, y: frame.maxY - 6, width: 14, height: 2.5)
                (tile.isCurrent ? accent : NSColor.tertiaryLabelColor).setFill()
                NSBezierPath(roundedRect: bar, xRadius: 1.25, yRadius: 1.25).fill()
            }

            if hovered == index && tile.removable {
                let badge = removeRect(index)
                NSColor.labelColor.setFill()
                NSBezierPath(ovalIn: badge).fill()
                let cross = NSBezierPath()
                let c = NSPoint(x: badge.midX, y: badge.midY), r: CGFloat = 3
                cross.move(to: NSPoint(x: c.x - r, y: c.y - r)); cross.line(to: NSPoint(x: c.x + r, y: c.y + r))
                cross.move(to: NSPoint(x: c.x + r, y: c.y - r)); cross.line(to: NSPoint(x: c.x - r, y: c.y + r))
                cross.lineWidth = 1.5
                cross.lineCapStyle = .round
                NSColor.windowBackgroundColor.setStroke()
                cross.stroke()
            }
        }

        let addFrame = rect(tiles.count)
        let add = NSBezierPath(roundedRect: addFrame.insetBy(dx: 0.75, dy: 0.75), xRadius: 6, yRadius: 6)
        if hovered == tiles.count { NSColor.quaternaryLabelColor.setFill(); add.fill() }
        add.setLineDash([3, 3], count: 2, phase: 0)
        add.lineWidth = 1.5
        NSColor.tertiaryLabelColor.setStroke()
        add.stroke()
        let plus = NSBezierPath()
        let c = NSPoint(x: addFrame.midX, y: addFrame.midY), r: CGFloat = 5
        plus.move(to: NSPoint(x: c.x - r, y: c.y)); plus.line(to: NSPoint(x: c.x + r, y: c.y))
        plus.move(to: NSPoint(x: c.x, y: c.y - r)); plus.line(to: NSPoint(x: c.x, y: c.y + r))
        plus.lineWidth = 1.5
        plus.lineCapStyle = .round
        NSColor.secondaryLabelColor.setStroke()
        plus.stroke()
    }
}

// MARK: - Instant switch: synthetic Dock swipe (adapted from Spacewalk, MIT)

enum DockSwipe {
    enum Phase: Int64 { case began = 1, changed = 2, ended = 4 }

    static let gestureEventType: Int64 = 29
    static let dockControlEventType: Int64 = 30
    static let dockSwipeHIDType: Int64 = 23
    static let horizontalMotion: Int64 = 1
    static let eventTag: Int64 = 0x494E_5354 // 'INST'
    static let rawPayloadTag = 4205

    static func field(_ number: UInt32) -> CGEventField { unsafeBitCast(number, to: CGEventField.self) }
    static let eventTypeField = field(55)
    static let hidTypeField = field(110)
    static let swipeMaskField = field(115)
    static let motionField = field(123)
    static let progressField = field(124)
    static let positionXField = field(125)
    static let positionYField = field(126)
    static let velocityXField = field(129)
    static let velocityYField = field(130)
    static let phaseField = field(132)

    /// macOS 27+ validates a serialized IOHID payload on these events.
    static var usesAugmentedEvents: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 }

    static var postedSign: Double {
        guard usesAugmentedEvents else { return 1 }
        let natural = CFPreferencesCopyAppValue("com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication) as? Bool ?? true
        return natural ? 1 : -1
    }

    static func post(right: Bool, steps: Int) {
        for _ in 0..<max(1, steps) {
            if usesAugmentedEvents {
                var events: [CGEvent] = []
                for phase in [Phase.began, .changed, .ended] {
                    guard let dock = augmentedEvent(phase, right: right), let event = augment(dock) else { return }
                    event.setIntegerValueField(.eventSourceUserData, value: eventTag)
                    events.append(event)
                }
                for event in events { postPair(event) }
            } else {
                for phase in [Phase.began, .changed, .ended] {
                    plainEvent(phase, right: right)?.post(tap: .cgSessionEventTap)
                }
            }
        }
    }

    static func plainEvent(_ phase: Phase, right: Bool) -> CGEvent? {
        guard let event = CGEvent(source: nil) else { return nil }
        let progress = 1e-4 * (right ? 1.0 : -1.0) // not subnormal: those flush to zero and lose the sign
        let velocity = 2000.0 * (right ? 1.0 : -1.0)
        event.setIntegerValueField(eventTypeField, value: dockControlEventType)
        event.setIntegerValueField(hidTypeField, value: dockSwipeHIDType)
        event.setIntegerValueField(phaseField, value: phase.rawValue)
        event.setDoubleValueField(progressField, value: progress)
        event.setIntegerValueField(motionField, value: horizontalMotion)
        event.setDoubleValueField(velocityXField, value: velocity)
        event.setDoubleValueField(velocityYField, value: velocity)
        event.setIntegerValueField(.eventSourceUserData, value: eventTag)
        return event
    }

    static func augmentedEvent(_ phase: Phase, right: Bool) -> CGEvent? {
        guard let event = CGEvent(source: nil) else { return nil }
        let sign = postedSign
        event.setIntegerValueField(eventTypeField, value: dockControlEventType)
        event.setIntegerValueField(hidTypeField, value: dockSwipeHIDType)
        event.setIntegerValueField(phaseField, value: phase.rawValue)
        event.setDoubleValueField(progressField, value: (right ? -1e-4 : 1e-4) * sign)
        event.setIntegerValueField(motionField, value: horizontalMotion)
        event.setDoubleValueField(positionXField, value: 0.1)
        if phase == .ended {
            event.setDoubleValueField(velocityXField, value: (right ? -9999.0 : 9999.0) * sign)
        }
        return event
    }

    static func augment(_ event: CGEvent) -> CGEvent? {
        guard let data = event.data else { return nil }
        var bytes = [UInt8](data as Data)
        guard bytes.count >= 4, bytes[0] == 0, bytes[1] == 0, bytes[2] == 0, bytes[3] == 2 else { return nil }
        let payload = iohidPayload(phase: event.getIntegerValueField(phaseField),
                                   motion: event.getIntegerValueField(motionField),
                                   progress: event.getDoubleValueField(progressField),
                                   positionX: event.getDoubleValueField(positionXField),
                                   positionY: event.getDoubleValueField(positionYField),
                                   velocityX: event.getDoubleValueField(velocityXField),
                                   velocityY: event.getDoubleValueField(velocityYField),
                                   mask: event.getIntegerValueField(swipeMaskField),
                                   timestamp: event.timestamp)
        bytes.append(UInt8((payload.count >> 8) & 0xFF))
        bytes.append(UInt8(payload.count & 0xFF))
        bytes.append(UInt8((rawPayloadTag >> 8) & 0xFF))
        bytes.append(UInt8(rawPayloadTag & 0xFF))
        bytes.append(contentsOf: payload)
        return CGEvent(withDataAllocator: nil, data: Data(bytes) as CFData)
    }

    static func postPair(_ dock: CGEvent) {
        guard let companion = CGEvent(source: nil) else { return }
        companion.setIntegerValueField(.eventSourceUserData, value: eventTag)
        companion.setIntegerValueField(eventTypeField, value: gestureEventType)
        dock.post(tap: .cgSessionEventTap)
        companion.post(tap: .cgSessionEventTap)
    }

    static func fixed1616(_ value: Double) -> Int32 {
        let fixed = Int32(truncatingIfNeeded: Int64(value * 65536.0))
        if fixed == 0 && value != 0 { return value > 0 ? 1 : -1 }
        return fixed
    }

    static func iohidPayload(phase: Int64, motion: Int64, progress: Double, positionX: Double, positionY: Double,
                             velocityX: Double, velocityY: Double, mask: Int64, timestamp: UInt64) -> [UInt8] {
        let includeVelocity = velocityX != 0 || velocityY != 0 || phase == Phase.ended.rawValue
        var bytes: [UInt8] = []
        func le<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
        le(timestamp != 0 ? timestamp : mach_absolute_time())
        le(UInt64(0))
        le(UInt32(0))
        le(UInt32(0))
        le(UInt32(includeVelocity ? 2 : 1))
        le(UInt32(40))
        le(UInt32(23))
        le(UInt32((UInt32(truncatingIfNeeded: phase) & 0xFF) << 24))
        bytes.append(contentsOf: [0, 0, 0, 0])
        le(fixed1616(positionX))
        le(fixed1616(positionY))
        le(Int32(0))
        le(UInt32(truncatingIfNeeded: mask))
        le(UInt16(truncatingIfNeeded: motion))
        le(UInt16(3))
        le(fixed1616(progress))
        if includeVelocity {
            le(UInt32(28))
            le(UInt32(9))
            le(UInt32(0))
            bytes.append(contentsOf: [1, 0, 0, 0])
            le(fixed1616(velocityX))
            le(fixed1616(velocityY))
            le(Int32(0))
        }
        return bytes
    }
}

// MARK: - Switching

final class Switcher {
    private let queue = DispatchQueue(label: "spaceyeeter.switch")
    private var previous: [String: Int] = [:]   // display uuid -> index we came from

    func perform(_ action: Action, wrap: Bool) {
        queue.async { self.run(action, wrap: wrap) }
    }


    private func run(_ action: Action, wrap: Bool) {
        guard let display = SkyLight.cursorDisplay() else { log("switch \(action): can't read Spaces"); return }
        let count = display.spaces.count
        let from = display.current
        var to: Int
        switch action {
        case .index(let n): to = n - 1
        case .next: to = from + 1 < count ? from + 1 : (wrap ? 0 : from)
        case .prev: to = from > 0 ? from - 1 : (wrap ? count - 1 : from)
        case .back: to = previous[display.uuid] ?? from
        }
        guard to >= 0, to < count, to != from else {
            log("switch \(action): nothing to do (on \(from + 1) of \(count))")
            return
        }
        previous[display.uuid] = from

        // Post all steps at once, then confirm; retry once with whatever is left if the Dock dropped some.
        let start = Date()
        var remaining = to - from
        for attempt in 1...2 where remaining != 0 {
            DockSwipe.post(right: remaining > 0, steps: abs(remaining))
            let deadline = Date().addingTimeInterval(0.6)
            while Date() < deadline {
                usleep(3000)
                guard let now = SkyLight.cursorDisplay(), now.uuid == display.uuid else { continue }
                remaining = to - now.current
                if remaining == 0 {
                    log("switch \(from + 1) -> \(to + 1) of \(count): done in \(Int(Date().timeIntervalSince(start) * 1000)) ms, attempt \(attempt)")
                    return
                }
            }
        }
        log("switch \(from + 1) -> \(to + 1) of \(count): FAILED, Dock didn't move (\(remaining) steps left). AX trusted: \(AXIsProcessTrusted())")
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    var config = Config()
    let switcher = Switcher()
    var tap: CFMachPort?
    var swallowedKeyUps = Set<UInt16>()
    /// Set while the Settings window records a shortcut: the next key press goes here, not to a switch.
    var recorder: ((Combo) -> Void)?
    var statusItem: NSStatusItem!
    var configModified: Date?
    var lastTrusted: Bool?
    lazy var settings = SettingsModel(app: self)
    var scrollTravel: CGFloat = 0   // trackpad distance scrolled over the badge since the last step
    var lastScrollStep = Date.distantPast
    let scrollStepDistance: CGFloat = 100    // trackpad points per Space
    let scrollStepCooldown: TimeInterval = 0.3   // minimum time between scroll steps
    var settingsWindow: NSWindow?
    let strip = SpacesStripView()
    /// One item for the life of the app: reassigning the strip to a fresh item on every rebuild let
    /// the discarded menu take the view down with it.
    lazy var stripItem: NSMenuItem = {
        let item = NSMenuItem()
        item.view = strip
        return item
    }()
    var tidyWork: DispatchWorkItem?
    var tidyPausedUntil = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        let firstRun = !FileManager.default.fileExists(atPath: Config.url.path)
        log("launched, macOS \(ProcessInfo.processInfo.operatingSystemVersionString), pid \(getpid()), SkyLight \(SkyLight.isAvailable)")
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateIndicator()
        // The Dock posts this after every switch, whoever made it (us, a swipe, Mission Control).
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            self?.updateIndicator()
            self?.scheduleTidy(after: 1)
        }
        // Catches the pointer moving to another display and Spaces being added or removed.
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.updateIndicator() }
        // Scrolling over the badge steps through Spaces. The badge's window is ours, so a local monitor sees it.
        NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let window = self.statusItem.button?.window, event.window === window else { return event }
            self.scrollOverBadge(event)
            return nil
        }
        reloadConfig()
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        installTap()
        // Retry the tap until Accessibility is granted, and pick up config edits.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.tap == nil { self.installTap() }
            self.scheduleTidy(after: 0)   // a window may have landed on the spare Space
            let modified = (try? FileManager.default.attributesOfItem(atPath: Config.url.path))?[.modificationDate] as? Date
            if modified != self.configModified {
                self.reloadConfig()
                self.settings.load()   // edited by hand: show it in the window too
            }
        }
        if firstRun { openSettings() }

        strip.onSelect = { [weak self] number in
            guard let self else { return }
            self.switcher.perform(.index(number), wrap: self.config.wrap)
        }
        strip.onAdd = { [weak self] in
            guard let self else { return }
            guard self.tap != nil else { self.openAccessibility(); return }
            MissionControl.addSpace { _ in self.updateIndicator() }
        }
        strip.onRemove = { [weak self] tile in self?.removeSpace(tile) }
    }

    func removeSpace(_ tile: SpacesStripView.Tile) {
        guard tap != nil else { openAccessibility(); return }
        if tile.occupied {
            let alert = NSAlert()
            alert.messageText = "Remove Space \(tile.number)?"
            alert.informativeText = "It has windows on it. macOS will move them to a neighbouring Space."
            alert.addButton(withTitle: "Remove")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        MissionControl.removeSpace(id: tile.id) { [weak self] _ in self?.updateIndicator() }
    }

    // MARK: Keep one empty Space ready

    func scheduleTidy(after delay: TimeInterval) {
        guard config.spare else { return }
        tidyWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.tidySpaces() }
        tidyWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// One step at a time: add a Space when the last one gets used, or remove an empty Space that
    /// isn't the last one or the one you're on. Repeats until there's nothing to do.
    func tidySpaces() {
        guard config.spare, tap != nil, !MissionControl.busy, Date() > tidyPausedUntil,
              let display = SkyLight.cursorDisplaySpaces(), let occupied = SkyLight.occupiedSpaces() else { return }
        let desktops = display.spaces.indices.filter { !display.spaces[$0].isFullscreen }
        guard let last = desktops.last else { return }
        let after: (Bool) -> Void = { [weak self] ok in
            guard let self else { return }
            self.updateIndicator()
            if ok { self.scheduleTidy(after: 0.5) } else { self.tidyPausedUntil = Date().addingTimeInterval(60) }
        }
        if occupied.contains(display.spaces[last].id) {
            log("spare: Space \(last + 1) is in use, adding an empty one")
            MissionControl.addSpace(done: after)
        } else if let empty = desktops.dropLast().first(where: { $0 != display.current && !occupied.contains(display.spaces[$0].id) }) {
            log("spare: Space \(empty + 1) is empty, removing it")
            MissionControl.removeSpace(id: display.spaces[empty].id, done: after)
        }
    }

    @objc func toggleSpare() {
        config.spare.toggle()
        try? Config.write(wrap: config.wrap, spare: config.spare, entries: config.entries)
        reloadConfig()
        settings.load()
        tidyPausedUntil = .distantPast
        scheduleTidy(after: 0.3)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let display = SkyLight.cursorDisplaySpaces() else { strip.tiles = []; return }
        let occupied = SkyLight.occupiedSpaces()
        let desktops = display.spaces.filter { !$0.isFullscreen }.count
        strip.tiles = display.spaces.enumerated().map { index, space in
            SpacesStripView.Tile(id: space.id, number: index + 1, isCurrent: index == display.current,
                                 occupied: occupied?.contains(space.id) ?? false,
                                 removable: !space.isFullscreen && desktops > 1)
        }
    }

    /// Scroll down = next Space (the count goes up), scroll up = previous. Down and up mean the
    /// direction the content would move, so it follows your natural-scrolling setting.
    func scrollOverBadge(_ event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }   // ignore the trackpad's coasting after lift-off
        if event.phase == .began { scrollTravel = 0 }
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return }
        if !event.hasPreciseScrollingDeltas {
            stepFromScroll(down: delta < 0)   // mouse wheel: one Space per notch
            return
        }
        scrollTravel += delta                  // trackpad: one Space per scrollStepDistance of swipe
        if abs(scrollTravel) >= scrollStepDistance {
            stepFromScroll(down: scrollTravel < 0)
            scrollTravel = 0
        }
    }

    private func stepFromScroll(down: Bool) {
        // A fast spin or long swipe still moves one Space at a time, not all of them at once.
        guard Date().timeIntervalSince(lastScrollStep) >= scrollStepCooldown else { return }
        lastScrollStep = Date()
        let action: Action = down ? .next : .prev
        log("scroll on badge -> \(action)")
        switcher.perform(action, wrap: config.wrap)
    }

    /// Menu bar shows "2/5": current Space / Spaces on the display under the pointer.
    func updateIndicator() {
        guard let button = statusItem.button else { return }
        guard let display = SkyLight.cursorDisplay() else {
            if button.image == nil {
                button.title = ""
                button.image = NSImage(systemSymbolName: "rectangle.2.swap", accessibilityDescription: "Space Yeeter 3000")
            }
            return
        }
        let text = "\(display.current + 1)/\(display.spaces.count)"
        guard button.title != text || button.image != nil else { return }
        button.image = nil
        button.attributedTitle = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium),
        ])
    }

    func installTap() {
        guard tap == nil else { return }
        let trusted = AXIsProcessTrusted()
        if trusted != lastTrusted { log("Accessibility trusted: \(trusted)"); lastTrusted = trusted }
        guard trusted else { rebuildMenu(); return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: tapCallback, userInfo: nil) else {
            log("event tap: creation FAILED although trusted")
            rebuildMenu(); return
        }
        log("event tap: installed, \(config.bindings.count) hotkeys")
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        rebuildMenu()
    }

    /// Runs on the main run loop for every key press system-wide. Returns nil to swallow the key.
    func handle(type: CGEventType, event: CGEvent) -> CGEvent? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            log("event tap: disabled by system (\(type.rawValue)), re-enabling")
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return event
        }
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        if type == .keyUp {
            return swallowedKeyUps.remove(keyCode) != nil ? nil : event
        }
        guard type == .keyDown else { return event }
        let combo = Combo(keyCode: keyCode, flags: event.flags)
        if let recorder {
            self.recorder = nil
            swallowedKeyUps.insert(keyCode)
            DispatchQueue.main.async { recorder(combo) }
            return nil
        }
        guard let action = config.bindings[combo] else { return event }
        log("key \(combo.text) -> \(action)")
        swallowedKeyUps.insert(keyCode)
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            switcher.perform(action, wrap: config.wrap)
        }
        return nil
    }

    func reloadConfig() {
        config = Config.load()
        configModified = (try? FileManager.default.attributesOfItem(atPath: Config.url.path))?[.modificationDate] as? Date
        rebuildMenu()
    }

    func rebuildMenu() {
        let menu = NSMenu()
        func info(_ title: String) { let item = NSMenuItem(title: title, action: nil, keyEquivalent: ""); item.isEnabled = false; menu.addItem(item) }
        if !SkyLight.isAvailable { info("⚠︎ Can't read Spaces on this macOS version") }
        if tap == nil {
            info("⚠︎ Needs Accessibility permission")
            menu.addItem(item("Open Accessibility Settings…", #selector(openAccessibility)))
            menu.addItem(item("Already Allowed? Reset Permission", #selector(resetAccessibility)))
        }
        for error in config.errors.prefix(8) { info("⚠︎ \(error)") }
        if autoRearrangeEnabled { info("⚠︎ \"Automatically rearrange Spaces\" is on") }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        if SkyLight.isAvailable {
            menu.addItem(.sectionHeader(title: "Spaces"))
            stripItem.menu?.removeItem(stripItem)   // an item lives in one menu at a time
            menu.addItem(stripItem)
            let spare = item("Keep One Empty Space Ready", #selector(toggleSpare))
            spare.state = config.spare ? .on : .off
            menu.addItem(spare)
            menu.addItem(.separator())
        }
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(item("Quit Space Yeeter 3000", #selector(NSApplication.terminate(_:)), key: "q"))
        menu.delegate = self
        statusItem.menu = menu
        settings.refreshStatus()
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: settings)))
            window.title = "Space Yeeter 3000 Settings"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(NSSize(width: 540, height: 600))
            window.center()
            settingsWindow = window
        }
        settings.load()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { settings.stopRecording() }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = action == #selector(NSApplication.terminate(_:)) ? NSApp : self
        return item
    }

    var autoRearrangeEnabled: Bool {
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        return (CFPreferencesCopyAppValue("mru-spaces" as CFString, "com.apple.dock" as CFString) as? Bool) ?? true
    }

    @objc func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    /// For "it's switched on but the app says it isn't": the entry belongs to an older signature of
    /// this app. Clear it and relaunch so macOS asks afresh.
    @objc func resetAccessibility() {
        log("Accessibility: resetting entry and relaunching")
        let reset = Process()
        reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        reset.arguments = ["reset", "Accessibility", Bundle.main.bundleIdentifier ?? "local.spaceyeeter"]
        try? reset.run()
        reset.waitUntilExit()
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? relaunch.run()
        NSApp.terminate(nil)
    }

    @objc func editConfig() { NSWorkspace.shared.open(Config.url) }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            NSAlert(error: error).runModal()
        }
        rebuildMenu()
    }
}

// MARK: - Settings window

final class SettingsModel: ObservableObject {
    struct Row: Identifiable {
        let id = UUID()
        var combo: Combo?
        var action: Action
    }

    unowned let app: AppDelegate
    private var loading = false
    private var localMonitor: Any?

    @Published var rows: [Row] = [] { didSet { save() } }
    @Published var wrap = true { didSet { save() } }
    @Published var spare = false { didSet { save(); app.scheduleTidy(after: 0.3) } }
    @Published var recordingID: UUID?
    @Published var errors: [String] = []
    @Published var trusted = false
    @Published var autoRearrange = false
    @Published var launchAtLogin = false
    @Published var spaceCount = 0

    init(app: AppDelegate) { self.app = app }

    func load() {
        loading = true
        defer { loading = false }
        let config = app.config
        rows = config.entries.map { Row(combo: $0.combo, action: $0.action) }
        wrap = config.wrap
        spare = config.spare
        errors = config.errors
        refreshStatus()
    }

    func refreshStatus() {
        trusted = app.tap != nil
        autoRearrange = app.autoRearrangeEnabled
        launchAtLogin = SMAppService.mainApp.status == .enabled
        spaceCount = SkyLight.cursorDisplay()?.spaces.count ?? 0
    }

    private func save() {
        guard !loading else { return }
        let entries = rows.compactMap { row in row.combo.map { (combo: $0, action: row.action) } }
        do {
            try Config.write(wrap: wrap, spare: spare, entries: entries)
        } catch {
            log("settings: save FAILED: \(error)")
        }
        app.reloadConfig()
        errors = app.config.errors
    }

    /// Combos bound more than once (the last one wins, like in the file).
    var duplicates: Set<Combo> {
        var seen = Set<Combo>(), dupes = Set<Combo>()
        for combo in rows.compactMap(\.combo) where !seen.insert(combo).inserted { dupes.insert(combo) }
        return dupes
    }

    /// Space numbers offered in the action menu.
    var spaceNumbers: ClosedRange<Int> {
        let used = rows.compactMap { if case .index(let n) = $0.action { return n } else { return nil } }.max() ?? 0
        return 1...max(9, spaceCount, used)
    }

    func addRow() {
        let used = Set(rows.compactMap { if case .index(let n) = $0.action { return n } else { return nil } })
        let next = (1...).first { !used.contains($0) }!
        let row = Row(combo: nil, action: .index(next))
        rows.append(row)
        startRecording(row.id)
    }

    func remove(_ id: UUID) {
        if recordingID == id { stopRecording() }
        rows.removeAll { $0.id == id }
    }

    func restoreDefaults() {
        stopRecording()
        try? Config.defaultText.write(to: Config.url, atomically: true, encoding: .utf8)
        app.reloadConfig()
        load()
    }

    func setLaunchAtLogin(_ on: Bool) {
        if on != (SMAppService.mainApp.status == .enabled) { app.toggleLogin() }
        refreshStatus()
    }

    func toggleRecording(_ id: UUID) {
        if recordingID == id { stopRecording() } else { startRecording(id) }
    }

    func startRecording(_ id: UUID) {
        stopRecording()
        recordingID = id
        let finish: (Combo) -> Void = { [weak self] combo in self?.recorded(combo, for: id) }
        // The event tap sees every key, including ones already bound or used by macOS menus.
        app.recorder = finish
        // Without Accessibility there's no tap: fall back to keys pressed in this window.
        if app.tap == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                finish(Combo(keyCode: event.keyCode, flags: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))))
                return nil
            }
        }
    }

    func stopRecording() {
        app.recorder = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        recordingID = nil
    }

    private func recorded(_ combo: Combo, for id: UUID) {
        stopRecording()
        // A bare Escape cancels; a row left without keys is dropped.
        if combo.keyCode == 53 && combo.modifiers == 0 {
            rows.removeAll { $0.id == id && $0.combo == nil }
            return
        }
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].combo = combo
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            if !model.trusted {
                Section {
                    HStack {
                        Label("Hotkeys need Accessibility permission.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Open Settings…") { model.app.openAccessibility() }
                    }
                    HStack {
                        Text("Already switched on but still seeing this? The entry is from an older build.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Reset Permission") { model.app.resetAccessibility() }
                    }
                }
            }
            if model.autoRearrange {
                Section {
                    Label("“Automatically rearrange Spaces based on most recent use” is on, so Space numbers keep changing. Turn it off in System Settings › Desktop & Dock.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }

            Section {
                if model.rows.isEmpty {
                    Text("No hotkeys yet.").foregroundStyle(.secondary)
                }
                ForEach($model.rows) { $row in
                    HotkeyRow(row: $row, model: model)
                }
                Button { model.addRow() } label: { Label("Add Hotkey", systemImage: "plus") }
                    .buttonStyle(.borderless)
            } header: {
                Text("Hotkeys")
            } footer: {
                Text("Click a shortcut, then press the keys. Esc cancels. Bound keys are swallowed, so the app in front won’t get them. Spaces are numbered in Mission Control order, on the display under the pointer.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Behavior") {
                Toggle("Next / Previous wrap around at the ends", isOn: $model.wrap)
                Toggle("Keep one empty Space ready at the end", isOn: $model.spare)
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
            }

            if !model.errors.isEmpty {
                Section("Problems in the config file") {
                    ForEach(model.errors, id: \.self) { Text($0).foregroundStyle(.red) }
                }
            }

            Section {
                HStack {
                    Button("Restore Defaults") { model.restoreDefaults() }
                    Spacer()
                    Button("Edit Config File…") { model.app.editConfig() }
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 460, minHeight: 360)
    }
}

struct HotkeyRow: View {
    @Binding var row: SettingsModel.Row
    @ObservedObject var model: SettingsModel

    var body: some View {
        let recording = model.recordingID == row.id
        let duplicate = row.combo.map { model.duplicates.contains($0) } ?? false
        HStack(spacing: 10) {
            Button { model.toggleRecording(row.id) } label: {
                Text(recording ? "Press keys…" : row.combo?.display ?? "Record Shortcut")
                    .font(.system(.body, design: .rounded).weight(.medium))
                    .foregroundStyle(recording ? Color.accentColor : row.combo == nil ? .secondary : .primary)
                    .frame(width: 130)
            }
            .buttonStyle(.bordered)
            .help(row.combo.map { "In the config file: \($0.text)" } ?? "")

            if duplicate {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .help("This shortcut is used more than once. The last one wins.")
            }

            Picker("Action", selection: $row.action) {
                ForEach(Array(model.spaceNumbers), id: \.self) { n in
                    Text("Go to Space \(n)").tag(Action.index(n))
                }
                Divider()
                Text("Next Space").tag(Action.next)
                Text("Previous Space").tag(Action.prev)
                Text("Back to last Space").tag(Action.back)
            }
            .labelsHidden()

            Button { model.remove(row.id) } label: { Image(systemName: "minus.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Remove")
        }
    }
}

let delegate = AppDelegate()

let tapCallback: CGEventTapCallBack = { _, type, event, _ in
    if let result = delegate.handle(type: type, event: event) { return Unmanaged.passUnretained(result) }
    return nil
}

// `SpaceYeeter --check [file]`: print the parsed config and the Spaces it sees, then exit.
if CommandLine.arguments.dropFirst().first == "--check" {
    var config = Config.load()
    if CommandLine.arguments.count > 2, let text = try? String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8) {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("spaceyeeter-check")
        try? text.write(to: temp, atomically: true, encoding: .utf8)
        config = Config.parse(contentsOf: temp)
    }
    print("SkyLight available: \(SkyLight.isAvailable)")
    if let d = SkyLight.cursorDisplay() { print("Display \(d.uuid): \(d.spaces.count) Spaces, on #\(d.current + 1)") }
    print("Accessibility granted: \(AXIsProcessTrusted())")
    print("wrap = \(config.wrap)")
    for (combo, action) in config.bindings.sorted(by: { $0.key.text < $1.key.text }) { print("\(combo.text) = \(action)") }
    for error in config.errors { print("ERROR \(error)") }
    exit(config.errors.isEmpty ? 0 : 1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
