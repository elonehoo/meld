import AppKit
@testable import Meld
import MeldCore
import XCTest

@MainActor private final class Driver: WindowDriver {
    var frames: [String: CGRect]
    var front: String?
    var activated = [String]()
    var writes = 0
    var sent = [[String: CGRect]]()
    var attempts = [String: Int]()
    var refuse = Set<String>()
    var minimumY = [String: CGFloat]()

    init(_ initial: [String: CGRect]) { frames = initial }
    func currentFrame(_ id: String) -> CGRect? { frames[id] }
    func setFrame(_ frame: CGRect, for id: String) -> CGRect? {
        attempts[id, default: 0] += 1
        guard !refuse.contains(id) else { return nil }
        var actual = frame
        if let bottom = minimumY[id] { actual.origin.y = max(actual.minY, bottom) }
        frames[id] = actual
        writes += 1
        return actual
    }
    func send(_ frames: [String: CGRect], from current: [String: CGRect]) {
        sent.append(frames)
        for (id, frame) in frames where !refuse.contains(id) { self.frames[id] = frame }
    }
    func waitForArrivals() {}
    func raise(_ id: String, activate: Bool) {
        front = id
        if activate { activated.append(id) }
    }
}

final class ArrangementTests: XCTestCase {
    private let main = Display.example
    private let side = Display(id: "ext", name: "test", frame: CGRect(x: -1200, y: -100, width: 1200, height: 880),
                               usable: CGRect(x: -1200, y: -100, width: 1200, height: 855))
    private let initial = [
        "a": CGRect(x: 20, y: 100, width: 300, height: 400),
        "b": CGRect(x: 100, y: 300, width: 500, height: 400),
        "c": CGRect(x: -800, y: 50, width: 440, height: 300),
        "d": CGRect(x: -500, y: 120, width: 440, height: 300)
    ]

    func testHiddenTabsStayWithTheirVisibleGroupAndSpace() {
        let state = GroupState(groups: [
            WindowGroup(windows: ["a", "b", "user"]),
            WindowGroup(windows: ["c", "d"])
        ])
        let hidden: Set<String> = ["b", "d"]
        XCTAssertEqual(TabVisibility.available(in: state, onScreen: ["a", "free"], hidden: hidden),
                       ["a", "b", "free"])
        XCTAssertEqual(TabVisibility.available(in: state, onScreen: ["c"], hidden: hidden), ["c", "d"])
        XCTAssertTrue(TabVisibility.available(in: state, onScreen: [], hidden: hidden).isEmpty)
        // A stale visible scan of a hiding window must not anchor its group.
        XCTAssertTrue(TabVisibility.available(in: state, onScreen: ["b"], hidden: hidden).isEmpty)
    }

    func testOnlyClosingOrDetachingTheFrontTabRevealsItsSuccessor() {
        var state = GroupState(groups: [WindowGroup(windows: ["a", "b", "c"])])
        let old = state.project(in: main.usable, visible: Set(state.ids))
        let hidden: Set<String> = ["b", "c"]
        func successors(_ present: Set<String>) -> Set<String> {
            TabVisibility.successors(in: state, previous: old, present: present, hidden: hidden)
        }
        XCTAssertTrue(successors(["a", "b", "c"]).isEmpty)
        XCTAssertEqual(successors(["b", "c"]), ["b"])
        XCTAssertEqual(successors(["c"]), ["c"])
        state.remove("a")
        XCTAssertEqual(successors(["a", "b", "c"]), ["b"])
        state.remove("b")
        XCTAssertTrue(successors(["a", "b", "c"]).isEmpty)
    }

    @MainActor func testHiddenTabsKeepTheirPlaceWithoutReceivingResizeAttempts() async throws {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        var state = GroupState(groups: [WindowGroup(windows: ["a", "b", "c"])])
        let visible = Set(state.ids)
        manager.apply(state, on: main, displays: [main], visible: visible)
        driver.refuse = ["b", "c"]
        let attempts = driver.attempts
        let issues = manager.apply(state, on: main, displays: [main], visible: visible,
                                   inset: 60, force: true, hidden: ["b", "c"])
        XCTAssertTrue(issues.isEmpty && manager.pending.isEmpty)
        XCTAssertEqual(manager.plans[main.id]?.projected.first?.windows, ["a", "b", "c"])
        XCTAssertEqual(driver.attempts["b"], attempts["b"])
        XCTAssertEqual(driver.attempts["c"], attempts["c"])
        driver.refuse = ["c"]
        state.select("b")
        manager.apply(state, on: main, displays: [main], visible: visible, inset: 60, hidden: ["a", "c"])
        XCTAssertEqual(driver.frames["b"], driver.frames["a"])
        XCTAssertEqual(driver.front, "b")
    }

    @MainActor func testRealFramePlanAndNonDestructiveTabSwitch() async throws {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        var state = GroupState()
        state.merge(["a", "b"])
        let visible: Set<String> = ["a", "b"]
        func apply(_ activate: String? = nil) {
            manager.apply(state, on: main, displays: [main], visible: visible, inset: 10, activate: activate)
        }
        apply()
        let plan = try XCTUnwrap(manager.plans[main.id])
        XCTAssertEqual(plan.tabs.count, 1)
        XCTAssertEqual(driver.frames["a"], CGRect(x: 10, y: 10, width: 1420, height: 792))
        XCTAssertEqual(driver.frames["a"], driver.frames["b"])
        XCTAssertEqual(driver.front, "a")
        state.select("b")
        apply("b")
        XCTAssertEqual(driver.front, "b")
        XCTAssertEqual(driver.activated, ["b"])
        XCTAssertEqual(driver.writes, 2)
        state.remove("a")
        apply()
        XCTAssertEqual(driver.frames["a"], initial["a"])
        XCTAssertEqual(driver.frames["b"], initial["b"])
        manager.restoreAll(displays: [main, side])
        XCTAssertEqual(initial, driver.frames)
    }

    @MainActor func testMinimizedAndZoomedGroupReturnWithoutOverwritingOriginals() async throws {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        var state = GroupState()
        let canvas = main.usable.insetBy(dx: 10, dy: 10)
        let placed = CGRect(x: 120, y: 140, width: 880, height: 560)
        let id = try XCTUnwrap(state.merge(["a", "b"], frame: placed, in: canvas))
        func apply(_ ids: Set<String>) {
            manager.apply(state, on: main, displays: [main], visible: ids, inset: 10)
        }
        apply(["a", "b"])
        let grouped = driver.frames
        XCTAssertEqual(driver.frames["a"]?.width, 880)
        apply(["b"])
        XCTAssertEqual(driver.frames["b"], grouped["b"])
        apply(["a", "b"])
        XCTAssertEqual(driver.frames, grouped)
        state.editGroup(id) { $0.zoomed = true }
        apply(["a", "b"])
        XCTAssertEqual(driver.frames["a"]?.width, 1420)
        state.editGroup(id) { $0.zoomed = false }
        apply(["a", "b"])
        XCTAssertEqual(driver.frames, grouped)
        manager.restoreAll(displays: [main])
        XCTAssertEqual(initial, driver.frames)
    }

    @MainActor func testFailedTabPlacementRetriesOnlyThatWindow() async {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        var state = GroupState()
        state.merge(["a", "b"])
        driver.refuse = ["b"]
        func update() -> Set<String> {
            manager.apply(state, on: main, displays: [main], visible: ["a", "b"], inset: 10)
        }
        XCTAssertEqual(update(), ["b"])
        XCTAssertEqual(manager.pending, ["b"])
        driver.refuse = []
        XCTAssertTrue(update().isEmpty)
        XCTAssertTrue(manager.pending.isEmpty)
        XCTAssertEqual(driver.attempts, ["a": 1, "b": 2])
        XCTAssertEqual(driver.frames["a"], driver.frames["b"])
    }

    @MainActor func testConfirmedFrontDropDoesNotAskBusyWindowToResizeOrActivateAgain() async throws {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        var state = GroupState()
        state.attach("b", to: "a")
        let target = try XCTUnwrap(Plan(state: state, bounds: main.usable, visible: ["a", "b"]).targets["b"])
        manager.remember("b", frame: initial["b"]!)
        driver.frames["b"] = target
        driver.refuse = ["b"]
        let issues = manager.apply(state, on: main, displays: [main], visible: ["a", "b"],
                                   activate: "b", frontDropFrame: target)
        XCTAssertTrue(issues.isEmpty)
        XCTAssertNil(driver.attempts["b"])
        XCTAssertTrue(driver.activated.isEmpty)
        XCTAssertEqual(driver.frames["a"], target)
        driver.refuse = []
        manager.restoreAll(displays: [main])
        XCTAssertEqual(driver.frames, initial)
    }

    @MainActor func testWindowsLeaveAndReturnOnceHoweverLongTheDrag() async throws {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        var state = GroupState()
        let id = try XCTUnwrap(state.merge(["a", "b"]))
        func apply() { manager.apply(state, on: main, displays: [main], visible: ["a", "b"], inset: 10) }
        apply()
        let start = try XCTUnwrap(manager.plans[main.id]).targets
        // An unmanaged window has no original frame to return to.
        manager.sendAway(start.merging(["c": initial["c"]!]) { a, _ in a }, from: main, displays: [main])
        XCTAssertEqual(manager.away, start)
        XCTAssertEqual(driver.frames["c"], initial["c"])
        let waiting = driver.frames
        XCTAssertNotEqual(waiting["a"], start["a"])
        for x in 1...50 {
            state.editGroup(id) { $0.place(CGRect(x: 50 + x, y: 120, width: 860, height: 560),
                                          in: main.usable.insetBy(dx: 10, dy: 10)) }
            manager.preview(state, on: main, visible: ["a", "b"], inset: 10)
        }
        XCTAssertEqual(driver.frames, waiting)
        XCTAssertEqual(driver.sent.count, 1)
        // The last preview already is the plan for the release position.
        apply()
        let end = try XCTUnwrap(manager.plans[main.id]).targets
        XCTAssertEqual(driver.sent, [waiting.filter { start[$0.key] != nil }, end])
        XCTAssertEqual(driver.frames["a"], end["a"])
        XCTAssertEqual(driver.frames["b"], end["b"])
        XCTAssertTrue(manager.away.isEmpty)
        manager.sendAway(end, from: main, displays: [main])
        manager.restoreAll(displays: [main])
        XCTAssertTrue(manager.away.isEmpty)
        XCTAssertEqual(driver.frames, initial)
    }

    @MainActor func testBusyAppIsBroughtBackWhenItAnswersAgain() async throws {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        var state = GroupState()
        state.merge(["a", "b"])
        func apply() -> Set<String> {
            manager.apply(state, on: main, displays: [main], visible: ["a", "b"], inset: 10)
        }
        XCTAssertTrue(apply().isEmpty)
        let targets = try XCTUnwrap(manager.plans[main.id]).targets
        manager.sendAway(targets, from: main, displays: [main])
        driver.refuse = ["b"]
        XCTAssertEqual(apply(), ["b"])
        XCTAssertEqual(manager.away, targets.filter { $0.key == "b" })
        XCTAssertEqual(driver.frames["a"], targets["a"])
        driver.refuse = []
        XCTAssertTrue(apply().isEmpty)
        XCTAssertTrue(manager.away.isEmpty)
        XCTAssertEqual(driver.frames["b"], targets["b"])
    }

    @MainActor func testTabReactivatedAfterChangingHeightGetsNewFrame() async throws {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        var state = GroupState()
        let display = Display(id: "4k", name: "4K", frame: CGRect(x: 0, y: 0, width: 3840, height: 2160),
                              usable: CGRect(x: 0, y: 0, width: 3840, height: 2160))
        let outer = CGRect(x: 2071, y: 10, width: 1759, height: 2140)
        let node = try XCTUnwrap(state.merge(["a", "b"], frame: outer, in: display.usable.insetBy(dx: 10, dy: 10)))
        func apply() { manager.apply(state, on: display, displays: [display], visible: ["a", "b"], inset: 10) }
        apply()
        let expected = CGRect(x: 2071, y: 10, width: 1759, height: 2102)
        let actual = CGRect(x: 2071, y: 10, width: 1759, height: 2118)
        XCTAssertEqual(driver.frames["a"], expected)
        driver.frames["b"] = actual
        state.select("b")
        apply()
        XCTAssertEqual(driver.frames["b"], expected)
        driver.frames["b"] = actual
        XCTAssertFalse(manager.protectHeader(node, on: display.id))
        XCTAssertEqual(driver.frames["b"], expected)
        driver.frames["b"] = expected.offsetBy(dx: 0, dy: 16)
        XCTAssertFalse(manager.protectHeader(node, on: display.id))
        XCTAssertEqual(driver.frames["b"], expected)
        XCTAssertEqual(driver.attempts["a"], 1)
        XCTAssertEqual(driver.attempts["b"], 4)
    }

    @MainActor func testStableWindowConstraintDoesNotCauseRepeatedWrites() async throws {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        var state = GroupState()
        let node = try XCTUnwrap(state.merge(["a", "b"]))
        manager.apply(state, on: main, displays: [main], visible: ["a", "b"], inset: 10)
        driver.frames["a"]?.size.height += 16
        driver.refuse.insert("a")
        for _ in 0..<8 { XCTAssertTrue(manager.protectHeader(node, on: main.id)) }
        XCTAssertEqual(driver.attempts["a"], 2)
        manager.restoreAll(displays: [main])
        XCTAssertFalse(manager.protectHeader(node, on: main.id))
    }

    @MainActor func testGroupFitsTheActualBottomLimitWhilePreservingBothTitleBars() async throws {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        var state = GroupState()
        let node = try XCTUnwrap(state.merge(["a", "b"]))
        driver.minimumY["a"] = 32
        func apply() { manager.apply(state, on: main, displays: [main], visible: ["a", "b"], inset: 10) }
        apply()
        let group = try XCTUnwrap(manager.plans[main.id]?.groups[node])
        XCTAssertTrue(manager.protectHeader(node, on: main.id))
        XCTAssertTrue(manager.fitAboveBottom(group, on: main))
        apply()
        let result = try XCTUnwrap(manager.plans[main.id]?.groups[node])
        XCTAssertEqual(result.strip, group.strip)
        XCTAssertEqual(driver.frames["a"], driver.frames["b"])
        XCTAssertEqual(driver.frames["a"]?.maxY, group.strip.minY)
        XCTAssertEqual(driver.frames["a"]?.minY, 32)
        XCTAssertFalse(manager.protectHeader(node, on: main.id))
        driver.minimumY.removeAll()
        manager.restoreAll(displays: [main])
        apply()
        XCTAssertEqual(manager.plans[main.id]?.groups[node]?.outer, group.outer)
    }

    @MainActor func testDisconnectedDisplaysDoNotLoseWindows() async {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        var state = GroupState()
        state.merge(["c", "d"])
        manager.apply(state, on: side, displays: [main, side], visible: ["c", "d"], inset: 8)
        XCTAssertEqual(driver.frames["c"]?.minX, -1192)
        XCTAssertEqual(driver.frames["a"], initial["a"])
        manager.restoreAll(displays: [main])
        XCTAssertTrue(main.usable.contains(driver.frames["c"]!))
        XCTAssertEqual(driver.frames["c"]?.size, initial["c"]?.size)
        XCTAssertEqual([main, side].owner(of: initial["c"]!), side)
    }

    @MainActor func testFailedWindowReportedAndCompanionStillArranged() async {
        let driver = Driver(initial)
        driver.refuse = ["b"]
        let manager = Arrangement(driver)
        var state = GroupState()
        state.merge(["a", "b"])
        let issues = manager.apply(state, on: main, displays: [main], visible: ["a", "b"], inset: 10)
        XCTAssertEqual(issues, ["b"])
        XCTAssertEqual(driver.frames["b"], initial["b"])
        XCTAssertNotEqual(driver.frames["a"], initial["a"])
    }

    @MainActor func testDemoStoreGroupAttachSplitZoomAndDissolve() async throws {
        let store = MeldStore()
        let windows = store.visibleIDs
        XCTAssertEqual(store.state.groups.count, 1)
        let groupID = try XCTUnwrap(store.state.groups.first?.id)
        store.attachWindow(windows[3], to: windows[0])
        XCTAssertEqual(store.state.group(id: groupID)?.windows.count, 4)
        store.switchTab(step: 1, in: groupID, activate: false)
        XCTAssertEqual(store.focused, windows[0])
        store.toggleSplit(groupID)
        XCTAssertNotNil(store.state.group(id: groupID)?.split)
        store.toggleZoom(groupID, activate: false)
        XCTAssertEqual(store.state.group(id: groupID)?.zoomed, true)
        store.toggleZoom(groupID, activate: false)
        XCTAssertEqual(store.state.group(id: groupID)?.zoomed, false)
        store.dissolveAll()
        XCTAssertTrue(store.managed.isEmpty)
        store.mergeDemoWindows()
        XCTAssertEqual(store.managed.count, 4)
    }

    @MainActor func testVisibleGroupsAndDissolveAllStayIsolatedPerSpace() throws {
        let suite = "com.elonehoo.Meld.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MeldStore(defaults: defaults)
        func win(_ id: String) -> ManagedWindow {
            ManagedWindow(id: id, pid: 1, bundleID: "com.example.\(id)", appName: id, title: id,
                          frame: main.usable, minimized: false, onScreen: true)
        }
        store.desktop.state.clear()
        let space1Group = try XCTUnwrap(store.desktop.state.merge(["s1-a", "s1-b"]))
        let space2Group = try XCTUnwrap(store.desktop.state.merge(["s2-a", "s2-b"]))

        // Simulate Space 2 being active (only Space 2 windows are on screen).
        store.windows = [win("s2-a"), win("s2-b"), win("s2-float")]
        store.focused = nil
        XCTAssertEqual(store.visibleGroups.map(\.id), [space2Group])
        XCTAssertEqual(store.activeGroup?.id, space2Group)
        XCTAssertEqual(store.activeGroupTarget, "s2-a")

        // Dissolving all on Space 2 leaves Space 1's group intact.
        store.dissolveAll()
        XCTAssertTrue(store.visibleGroups.isEmpty)
        XCTAssertNil(store.activeGroup)
        XCTAssertNil(store.activeGroupTarget)
        XCTAssertEqual(store.state.groups.map(\.id), [space1Group])

        // Switching back to Space 1 shows Space 1's group intact.
        store.windows = [win("s1-a"), win("s1-b")]
        XCTAssertEqual(store.visibleGroups.map(\.id), [space1Group])
        XCTAssertEqual(store.activeGroup?.id, space1Group)
    }

    func testRestorationRequiresAnUnambiguousMatchWithoutStoringTitles() throws {
        func item(_ id: String, _ title: String) -> ManagedWindow {
            ManagedWindow(id: id, pid: 123, bundleID: "test.meld", appName: "Test", title: title,
                          frame: main.usable, minimized: false, onScreen: true)
        }
        var saved = Desktop()
        saved.state.merge(["first", "second"])
        saved.remember([item("first", "private-test-title"), item("second", "second-title")])
        let data = try JSONEncoder().encode(saved)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private-test-title"))
        var copy = try JSONDecoder().decode(Desktop.self, from: data)
        copy.reconnect([item("new", "different"), item("second", "second-title")])
        XCTAssertEqual(copy.state.ids, ["first", "second"])
        copy.reconnect([item("new", "private-test-title"), item("other", "private-test-title"), item("second", "second-title")])
        XCTAssertEqual(copy.state.ids, ["first", "second"])
        copy.reconnect([item("new", "private-test-title"), item("second", "second-title")])
        XCTAssertEqual(copy.state.ids, ["new", "second"])
    }
}
