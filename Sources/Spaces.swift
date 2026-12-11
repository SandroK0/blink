// The Spaces on the display under the pointer, read from macOS's private SkyLight framework (read-only).
//
// Interface: `Spaces.snapshot(withWindows:)` returns a `SpaceSnapshot` value. Everything else that
// knows about SkyLight's dictionaries, Space numbering, full-screen Spaces or which Spaces have
// windows lives here. `Spaces.parse` and `Spaces.spacesWithWindows` are the internal seam the tests
// use: they take the raw system data, so fixtures can stand in for a real Mac.

import AppKit

/// One Space, in Mission Control order.
struct Space: Equatable {
    enum Kind: Equatable {
        case desktop      // an ordinary Space you can add, remove and put windows on
        case fullScreen   // a full-screen app's own Space
    }

    let id: UInt64
    /// 1-based position in Mission Control, full-screen Spaces included. What hotkeys and the badge show.
    let number: Int
    let kind: Kind
    /// nil when not asked for (`withWindows: false`) or when macOS can't tell. Never treat nil as empty.
    let hasWindows: Bool?
}

/// The Spaces of one display at one moment.
struct SpaceSnapshot: Equatable {
    let displayUUID: String
    let displayID: CGDirectDisplayID
    let spaces: [Space]
    let currentIndex: Int

    var current: Space { spaces[currentIndex] }
    var desktops: [Space] { spaces.filter { $0.kind == .desktop } }
    func index(of id: UInt64) -> Int? { spaces.firstIndex { $0.id == id } }
}

enum Spaces {
    static var isAvailable: Bool { mainConnection != nil && managedDisplaySpacesFn != nil }

    /// The display under the pointer (where the Dock acts). `withWindows` also fills in
    /// `Space.hasWindows`, which costs one system call per window on screen: keep it off the hot paths.
    static func snapshot(withWindows: Bool = false) -> SpaceSnapshot? {
        guard let raw = managedDisplaySpacesFn?(connection)?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let displayID = cursorDisplayID()
        return parse(managedDisplays: raw, displayUUID: uuid(of: displayID), displayID: displayID,
                     windowSpaces: withWindows ? windowSpaces() : nil)
    }

    /// Every display's Spaces, the display under the pointer first. Window info is not filled in.
    static func allSnapshots() -> [SpaceSnapshot] {
        guard let raw = managedDisplaySpacesFn?(connection)?.takeRetainedValue() as? [[String: Any]] else { return [] }
        let pointer = uuid(of: cursorDisplayID())
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &displays, &count)
        let ids = Dictionary(displays.prefix(Int(count)).compactMap { id in uuid(of: id).map { ($0, id) } },
                             uniquingKeysWith: { first, _ in first })
        let snapshots = raw.compactMap { display -> SpaceSnapshot? in
            guard let uuid = display["Display Identifier"] as? String else { return nil }
            return parse(managedDisplays: [display], displayUUID: uuid, displayID: ids[uuid] ?? CGMainDisplayID(), windowSpaces: nil)
        }
        // With one shared set of Spaces macOS reports a single "Main" display: that's the pointer's.
        return snapshots.filter { $0.displayUUID == pointer } + snapshots.filter { $0.displayUUID != pointer }
    }

    /// The Spaces a window is on: one, several for a window on all Spaces, nil when macOS can't tell.
    static func spaceIDs(ofWindow id: CGWindowID) -> [UInt64]? {
        guard let spacesFor = spacesForWindowsFn,
              let ids = spacesFor(connection, 0x7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [NSNumber],
              !ids.isEmpty else { return nil }
        return ids.map(\.uint64Value)
    }

    // MARK: Internal seam (pure; the tests drive these with fixtures)

    /// Builds a snapshot from `SLSCopyManagedDisplaySpaces` output. Picks the display whose
    /// identifier matches `displayUUID`, else the first one (as macOS reports a single "Main" display
    /// when "Displays have separate Spaces" is off). `windowSpaces` nil means window info unknown.
    static func parse(managedDisplays: [[String: Any]], displayUUID: String?, displayID: CGDirectDisplayID,
                      windowSpaces: Set<UInt64>?) -> SpaceSnapshot? {
        guard let display = managedDisplays.first(where: { ($0["Display Identifier"] as? String) == displayUUID }) ?? managedDisplays.first,
              let uuid = display["Display Identifier"] as? String,
              let list = display["Spaces"] as? [[String: Any]] else { return nil }
        let ids = list.compactMap { entry -> (UInt64, Space.Kind)? in
            guard let id = (entry["id64"] as? NSNumber)?.uint64Value else { return nil }
            return (id, (entry["type"] as? NSNumber)?.intValue == 4 ? .fullScreen : .desktop)
        }
        let spaces = ids.enumerated().map { index, item in
            Space(id: item.0, number: index + 1, kind: item.1, hasWindows: windowSpaces.map { $0.contains(item.0) })
        }
        guard let currentID = ((display["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value,
              let current = spaces.firstIndex(where: { $0.id == currentID }) else { return nil }
        return SpaceSnapshot(displayUUID: uuid, displayID: displayID, spaces: spaces, currentIndex: current)
    }

    /// Ids of Spaces holding at least one normal window, from a `CGWindowListCopyWindowInfo` list.
    /// Normal: layer 0, visible, at least 60×40. `spacesForWindow` returns nil when it can't tell.
    static func spacesWithWindows(windows: [[String: Any]], spacesForWindow: (CGWindowID) -> [UInt64]?) -> Set<UInt64> {
        var result = Set<UInt64>()
        for entry in windows {
            guard let id = normalWindowID(entry), let spaces = spacesForWindow(id) else { continue }
            result.formUnion(spaces)
        }
        return result
    }

    /// The window's id if it's a normal window (layer 0, visible, at least 60×40), else nil.
    static func normalWindowID(_ entry: [String: Any]) -> CGWindowID? {
        guard (entry[kCGWindowLayer as String] as? Int) == 0,
              (entry[kCGWindowAlpha as String] as? Double ?? 0) > 0,
              let id = entry[kCGWindowNumber as String] as? CGWindowID,
              let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: boundsDict),
              rect.width >= 60, rect.height >= 40 else { return nil }
        return id
    }

    // MARK: System access

    private static let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias ManagedDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias SpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private static let mainConnection = symbol("SLSMainConnectionID", MainConnection.self)
    private static let managedDisplaySpacesFn = symbol("SLSCopyManagedDisplaySpaces", ManagedDisplaySpaces.self)
    private static let spacesForWindowsFn = symbol("SLSCopySpacesForWindows", SpacesForWindows.self)
    private static let connection: Int32 = mainConnection?() ?? 0

    private static func windowSpaces() -> Set<UInt64>? {
        guard let spacesFor = spacesForWindowsFn,
              let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        return spacesWithWindows(windows: windows) { id in
            (spacesFor(connection, 0x7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [NSNumber])?.map(\.uint64Value)
        }
    }

    private static func cursorDisplayID() -> CGDirectDisplayID {
        guard let location = CGEvent(source: nil)?.location else { return CGMainDisplayID() }
        var id: CGDirectDisplayID = 0
        var count: UInt32 = 0
        CGGetDisplaysWithPoint(location, 1, &id, &count)
        return count == 0 ? CGMainDisplayID() : id
    }

    private static func uuid(of displayID: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
