// Tests for the Space snapshot module. Run with:  ./build.sh test
//
// Drives Spaces.parse and Spaces.spacesWithWindows with fixtures shaped like the real system data
// (SLSCopyManagedDisplaySpaces and CGWindowListCopyWindowInfo output), so no Mac state is involved.

import AppKit

// MARK: Fixtures

func space(_ id: UInt64, fullScreen: Bool = false) -> [String: Any] {
    ["id64": NSNumber(value: id), "type": NSNumber(value: fullScreen ? 4 : 0)]
}

func display(_ uuid: String, spaces: [[String: Any]], current: UInt64) -> [String: Any] {
    ["Display Identifier": uuid, "Spaces": spaces, "Current Space": ["id64": NSNumber(value: current)]]
}

func window(_ id: CGWindowID, layer: Int = 0, alpha: Double = 1, width: CGFloat = 800, height: CGFloat = 600) -> [String: Any] {
    [kCGWindowNumber as String: id,
     kCGWindowLayer as String: layer,
     kCGWindowAlpha as String: alpha,
     kCGWindowBounds as String: CGRect(x: 0, y: 0, width: width, height: height).dictionaryRepresentation]
}

let laptop = display("LAPTOP", spaces: [space(10), space(11), space(12, fullScreen: true), space(13)], current: 11)
let monitor = display("MONITOR", spaces: [space(20), space(21)], current: 20)

// MARK: Runner

var failures = 0
var count = 0
func check(_ condition: @autoclosure () -> Bool, _ name: String, line: Int = #line) {
    count += 1
    if !condition() { failures += 1; print("FAIL line \(line): \(name)") }
}

@main
struct SpacesTests {
    static func main() {
        // Display choice
        let onMonitor = Spaces.parse(managedDisplays: [laptop, monitor], displayUUID: "MONITOR", displayID: 2, windowSpaces: nil)
        check(onMonitor?.displayUUID == "MONITOR", "picks the display under the pointer by uuid")
        check(onMonitor?.displayID == 2, "keeps the display id it was given")
        let fallback = Spaces.parse(managedDisplays: [laptop, monitor], displayUUID: "UNKNOWN", displayID: 1, windowSpaces: nil)
        check(fallback?.displayUUID == "LAPTOP", "falls back to the first display (the single 'Main' one)")

        // Numbering, kinds, current
        let snap = Spaces.parse(managedDisplays: [laptop], displayUUID: "LAPTOP", displayID: 1, windowSpaces: nil)!
        check(snap.spaces.map(\.number) == [1, 2, 3, 4], "numbers are 1-based in Mission Control order")
        check(snap.spaces.map(\.id) == [10, 11, 12, 13], "keeps Space ids in order")
        check(snap.spaces[2].kind == .fullScreen, "type 4 is a full-screen Space")
        check(snap.spaces[2].number == 3, "full-screen Spaces count in the numbering")
        check(snap.desktops.map(\.id) == [10, 11, 13], "desktops leave out full-screen Spaces")
        check(snap.currentIndex == 1 && snap.current.id == 11 && snap.current.number == 2, "finds the current Space")
        check(snap.index(of: 13) == 3 && snap.index(of: 99) == nil, "index(of:) looks up by id")

        // Window info
        check(snap.spaces.allSatisfy { $0.hasWindows == nil }, "no window info asked: hasWindows is nil, not false")
        let withWindows = Spaces.parse(managedDisplays: [laptop], displayUUID: "LAPTOP", displayID: 1, windowSpaces: [11, 13, 99])!
        check(withWindows.spaces.map(\.hasWindows) == [false, true, false, true], "hasWindows comes from the window set")

        // Broken input
        let noCurrent = display("LAPTOP", spaces: [space(10)], current: 77)
        check(Spaces.parse(managedDisplays: [noCurrent], displayUUID: "LAPTOP", displayID: 1, windowSpaces: nil) == nil,
              "nil when the current Space isn't in the list")
        check(Spaces.parse(managedDisplays: [], displayUUID: "LAPTOP", displayID: 1, windowSpaces: nil) == nil,
              "nil when there are no displays")
        let skipsBad = display("LAPTOP", spaces: [space(10), ["type": NSNumber(value: 0)], space(11)], current: 11)
        check(Spaces.parse(managedDisplays: [skipsBad], displayUUID: "LAPTOP", displayID: 1, windowSpaces: nil)?.spaces.map(\.number) == [1, 2],
              "skips Spaces without an id and numbers the rest densely")

        // Which windows count
        let lookup: [CGWindowID: [UInt64]] = [1: [10], 2: [11], 3: [12], 4: [13], 5: [13], 6: [10, 11, 12, 13]]
        let found = Spaces.spacesWithWindows(windows: [
            window(1),                    // normal window on Space 10
            window(2, layer: 25),         // menu-bar level: ignored
            window(3, alpha: 0),          // invisible: ignored
            window(4, width: 40),         // too small: ignored
            window(7),                    // the lookup can't tell: ignored
        ], spacesForWindow: { lookup[$0] })
        check(found == [10], "only visible, normal-size, layer-0 windows with a known Space count")
        let sticky = Spaces.spacesWithWindows(windows: [window(6)], spacesForWindow: { lookup[$0] })
        check(sticky == [10, 11, 12, 13], "a window on all Spaces marks every Space")

        // Window switcher: which windows, and in what order
        func owned(_ id: CGWindowID, by pid: Int, layer: Int = 0) -> [String: Any] {
            var entry = window(id, layer: layer)
            entry[kCGWindowOwnerPID as String] = pid
            return entry
        }
        let windowSpaces: [CGWindowID: [UInt64]] = [1: [10], 2: [11], 3: [11], 4: [20], 5: [10, 11, 13], 6: [13]]
        let list = Windows.parse(windowList: [owned(1, by: 100), owned(2, by: 100), owned(3, by: 200), owned(4, by: 200),
                                              owned(5, by: 100), owned(6, by: 300), owned(7, by: 200), owned(8, by: 100, layer: 25)],
                                 apps: [100: "Chrome", 200: "Notes"], currentSpaces: [11, 20],
                                 spacesForWindow: { windowSpaces[$0] })
        check(list.map(\.id) == [1, 2, 3, 4, 5, 7], "keeps normal windows of listed apps, in list order")
        check(list.first { $0.id == 1 }?.appName == "Chrome", "names the owning app")
        check(list.first { $0.id == 5 }?.spaceID == 11, "a window on several Spaces belongs to the current one")
        check(list.first { $0.id == 7 }?.spaceID == nil, "unknown Space stays nil")

        let snapLaptop = Spaces.parse(managedDisplays: [laptop], displayUUID: "LAPTOP", displayID: 1, windowSpaces: nil)!
        let snapMonitor = Spaces.parse(managedDisplays: [monitor], displayUUID: "MONITOR", displayID: 2, windowSpaces: nil)!
        let groups = Windows.group(list, displays: [snapLaptop, snapMonitor])
        check(groups.map(\.title) == ["This Space", "Space 1", "Space 1 · other display", "Other"],
              "current Space first, then this display's others, then other displays, then unplaced")
        check(groups[0].windows.map(\.id) == [2, 3, 5], "keeps front-to-back order inside a Space")
        check(groups.flatMap(\.windows).count == list.count, "every window appears exactly once")
        check(Windows.group([], displays: [snapLaptop]).isEmpty, "no windows, no groups")

        // Which windows the switcher lists
        let big = AppWindow(id: 1, pid: 1, appName: "A", spaceID: 11, size: CGSize(width: 1200, height: 800))
        let strip = AppWindow(id: 2, pid: 1, appName: "A", spaceID: 11, size: CGSize(width: 1920, height: 41))
        let nowhere = AppWindow(id: 3, pid: 1, appName: "A", spaceID: nil, size: CGSize(width: 800, height: 600))
        check(Windows.isListed(big, nil, onCurrentSpace: true), "unchecked big window on a Space is listed")
        check(!Windows.isListed(strip, nil, onCurrentSpace: false), "unchecked toolbar strip is left out")
        check(!Windows.isListed(big, .notWindow, onCurrentSpace: false), "a panel or popup is left out")
        check(Windows.isListed(big, .notFound, onCurrentSpace: false), "a window an app won't name on another Space is kept")
        check(!Windows.isListed(big, .notFound, onCurrentSpace: true), "on the current Space every real window is findable")
        check(!Windows.isListed(nowhere, .window(minimized: false), onCurrentSpace: false), "a hidden window on no Space is left out")
        check(Windows.isListed(nowhere, .window(minimized: true), onCurrentSpace: false), "a minimized window is listed")
        check(Windows.isListed(strip, .window(minimized: false), onCurrentSpace: true), "a confirmed window counts at any size")

        // Most recently used first
        let a = AppWindow(id: 1, pid: 1, appName: "A", spaceID: 11), b = AppWindow(id: 2, pid: 1, appName: "A", spaceID: 11)
        let c = AppWindow(id: 3, pid: 1, appName: "A", spaceID: 11), d = AppWindow(id: 4, pid: 1, appName: "A", spaceID: 11)
        check(Windows.byRecency([a, b, c, d], recent: [3, 1]).map(\.id) == [3, 1, 2, 4], "used windows first, newest first, the rest in order")
        check(Windows.byRecency([a, b], recent: []).map(\.id) == [1, 2], "nothing used yet keeps the order")
        check(Windows.byRecency([a, b], recent: [9, 2]).map(\.id) == [2, 1], "ids of closed windows are ignored")

        print(failures == 0 ? "All \(count) checks passed" : "\(failures) of \(count) checks FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
