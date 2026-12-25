import CoreGraphics
@testable import Meld
import MeldCore
import XCTest

@MainActor private final class ReplacementDriver: WindowDriver {
    var frames: [String: CGRect]
    var raised = [String]()
    init(_ frames: [String: CGRect]) { self.frames = frames }
    func currentFrame(_ id: String) -> CGRect? { frames[id] }
    func setFrame(_ frame: CGRect, for id: String) -> CGRect? {
        frames[id] = frame
        return frame
    }
    func send(_ frames: [String: CGRect], from current: [String: CGRect]) {
        for (id, frame) in frames { self.frames[id] = frame }
    }
    func waitForArrivals() {}
    func raise(_ id: String, activate: Bool) { raised.append(id) }
}

final class TabReplacementTests: XCTestCase {
    private let groupFrame = CGRect(x: 2068, y: 48, width: 1762, height: 2102)
    private let vscodeTabs = [
        "uno.config.ts — elonehoo.me",
        "欢迎 — Nora.app",
        "欢迎 — plugin-kit",
        "AGENTS.md — agent-app-center",
    ]

    private func window(
        _ id: String,
        pid: pid_t = 53609,
        bundle: String = "com.microsoft.VSCode",
        title: String,
        frame: CGRect,
        tabTitles: [String] = []
    ) -> ManagedWindow {
        ManagedWindow(
            id: id, pid: pid, bundleID: bundle, appName: "Code",
            title: title, frame: frame, minimized: false, onScreen: true, tabTitles: tabTitles
        )
    }

    func testNativeTabSwitchMatchesByAXTabGroupEvenWhenFrameTemporarilyDiffers() {
        let oldSnap = WindowSnapshot(
            id: "53609:336803", pid: 53609, bundleID: "com.microsoft.VSCode",
            title: "uno.config.ts — elonehoo.me", frame: groupFrame, tabTitles: vscodeTabs
        )
        // Incoming tab hasn't finished resizing to match the active tab yet.
        let incoming = window(
            "53609:336801",
            title: "欢迎 — plugin-kit",
            frame: CGRect(x: 3, y: 1117, width: 1905, height: 1067),
            tabTitles: vscodeTabs
        )
        let mapping = TabReplacement.matches(
            missing: ["53609:336803"],
            candidates: [incoming],
            snapshots: ["53609:336803": oldSnap],
            targets: ["53609:336803": groupFrame]
        )
        XCTAssertEqual(mapping, ["53609:336803": "53609:336801"])
    }

    func testClosingSecondToLastNativeTabStillMatchesRemainingTab() {
        let oldSnap = WindowSnapshot(
            id: "53609:336803", pid: 53609, bundleID: "com.microsoft.VSCode",
            title: "uno.config.ts — elonehoo.me", frame: groupFrame,
            tabTitles: ["uno.config.ts — elonehoo.me", "欢迎 — Nora.app"]
        )
        // Only one tab left, so macOS hides the native tab bar (tabTitles == []).
        let remaining = window(
            "53609:336802",
            title: "欢迎 — Nora.app",
            frame: groupFrame,
            tabTitles: []
        )
        let mapping = TabReplacement.matches(
            missing: ["53609:336803"],
            candidates: [remaining],
            snapshots: ["53609:336803": oldSnap]
        )
        XCTAssertEqual(mapping, ["53609:336803": "53609:336802"])
    }

    func testFrameMatchFallbackWorksWithoutAXTabGroup() {
        let oldSnap = WindowSnapshot(
            id: "100:1", pid: 100, bundleID: "com.example.App",
            title: "Tab A", frame: groupFrame, tabTitles: []
        )
        let replacement = window(
            "100:2", pid: 100, bundle: "com.example.App",
            title: "Tab B", frame: groupFrame.offsetBy(dx: 2, dy: 0)
        )
        let distant = window(
            "100:3", pid: 100, bundle: "com.example.App",
            title: "Other Window", frame: CGRect(x: 40, y: 40, width: 600, height: 400)
        )
        let mapping = TabReplacement.matches(
            missing: ["100:1"],
            candidates: [distant, replacement],
            snapshots: ["100:1": oldSnap],
            targets: ["100:1": groupFrame]
        )
        XCTAssertEqual(mapping, ["100:1": "100:2"])
    }

    func testSimultaneousSamePIDWindowIsNeverFalselyMatched() {
        let oldSnap = WindowSnapshot(
            id: "53609:336803", pid: 53609, bundleID: "com.microsoft.VSCode",
            title: "Window A", frame: groupFrame, tabTitles: vscodeTabs,
            samePIDPeers: ["53609:999999"]
        )
        let separateWindow = window(
            "53609:999999",
            title: "欢迎 — Nora.app",
            frame: groupFrame,
            tabTitles: vscodeTabs
        )
        let mapping = TabReplacement.matches(
            missing: ["53609:336803"],
            candidates: [separateWindow],
            snapshots: ["53609:336803": oldSnap]
        )
        XCTAssertTrue(mapping.isEmpty)
    }

    func testDifferentProcessNeverMatches() {
        let oldSnap = WindowSnapshot(
            id: "53609:336803", pid: 53609, bundleID: "com.microsoft.VSCode",
            title: "uno.config.ts — elonehoo.me", frame: groupFrame, tabTitles: vscodeTabs
        )
        let otherApp = window(
            "99999:1", pid: 99999, bundle: "com.google.Chrome",
            title: "欢迎 — Nora.app", frame: groupFrame, tabTitles: vscodeTabs
        )
        let mapping = TabReplacement.matches(
            missing: ["53609:336803"],
            candidates: [otherApp],
            snapshots: ["53609:336803": oldSnap]
        )
        XCTAssertTrue(mapping.isEmpty)
    }

    @MainActor func testArrangementReplacePreservesOriginalFrameAndEnforcesPaneOnNewTab() throws {
        let display = Display.example
        let original = CGRect(x: 100, y: 120, width: 700, height: 500)
        let driftedTab2 = CGRect(x: 40, y: 80, width: 600, height: 420)
        let driver = ReplacementDriver([
            "chrome": CGRect(x: 20, y: 20, width: 800, height: 600),
            "code:tab1": original,
            "code:tab2": driftedTab2,
        ])
        let arrangement = Arrangement(driver)
        var state = GroupState()
        let groupID = try XCTUnwrap(state.merge(["chrome", "code:tab1"], frame: CGRect(x: 80, y: 60, width: 1100, height: 700), in: display.usable.insetBy(dx: 10, dy: 10)))
        state.editGroup(groupID) {
            $0.pair = ["chrome", "code:tab1"]
            $0.split = 0.5
        }
        arrangement.apply(state, on: display, displays: [display], visible: ["chrome", "code:tab1"], inset: 10)
        let rightPane = try XCTUnwrap(arrangement.plans[display.id]?.targets["code:tab1"])
        XCTAssertEqual(driver.frames["code:tab1"], rightPane)

        // Simulate switching VS Code's native tab from tab1 -> tab2.
        state.reconnect(["code:tab1": "code:tab2"])
        arrangement.replace(["code:tab1": "code:tab2"])
        arrangement.apply(state, on: display, displays: [display], visible: ["chrome", "code:tab2"], inset: 10)

        // Tab 2 is snapped into the exact right-hand split pane; tab 1 was not restored.
        XCTAssertEqual(driver.frames["code:tab2"], rightPane)
        XCTAssertEqual(driver.frames["code:tab1"], rightPane)
        XCTAssertEqual(state.group(id: groupID)?.pair, ["chrome", "code:tab2"])

        // Dissolving the group restores Tab 2 (active native tab) to Tab 1's original frame!
        state.clear()
        arrangement.apply(state, on: display, displays: [display], visible: ["chrome", "code:tab2"], inset: 10)
        XCTAssertEqual(driver.frames["code:tab2"], original)
        XCTAssertEqual(driver.frames["chrome"], CGRect(x: 20, y: 20, width: 800, height: 600))
    }

    func testOtherSpaceGroupIsNeverEligibleForReplacement() {
        var state = GroupState()
        state.merge(["lan:1", "chrome:1"])
        state.merge(["term:2", "code:tab1"])
        // On Space 2, none of Group 1's windows are present, while Group 2's
        // companion ("term:2") IS present and "code:tab1" switched to "code:tab2".
        let currentIDs: Set<String> = ["term:2", "code:tab2", "chrome:2"]
        let eligible = TabReplacement.eligibleMissing(in: state, currentIDs: currentIDs)
        XCTAssertEqual(eligible, ["code:tab1"])

        // Even if "chrome:2" on Space 2 shares the exact frame of "chrome:1" on Space 1,
        // it can never hijack Group 1 because "chrome:1" is not eligible.
        let chromeSnap = WindowSnapshot(
            id: "chrome:1", pid: 200, bundleID: "com.google.Chrome",
            title: "Docs", frame: groupFrame
        )
        let codeSnap = WindowSnapshot(
            id: "code:tab1", pid: 53609, bundleID: "com.microsoft.VSCode",
            title: "uno.config.ts — elonehoo.me", frame: groupFrame, tabTitles: vscodeTabs
        )
        let candidates = [
            window("chrome:2", pid: 200, bundle: "com.google.Chrome", title: "Mail", frame: groupFrame),
            window("code:tab2", title: "欢迎 — Nora.app", frame: groupFrame, tabTitles: vscodeTabs),
        ]
        let mapping = TabReplacement.matches(
            missing: eligible,
            candidates: candidates,
            snapshots: ["chrome:1": chromeSnap, "code:tab1": codeSnap]
        )
        XCTAssertEqual(mapping, ["code:tab1": "code:tab2"])
    }
}
