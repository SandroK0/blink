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

        print(failures == 0 ? "All \(count) checks passed" : "\(failures) of \(count) checks FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
