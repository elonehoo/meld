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
        "c": CGRect(x: -800, y: 50, width: 440, height: 300)
    ]

    @MainActor func testRealFramePlanAndNonDestructiveTabSwitch() async throws {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        var state = ViewState(layout: Preset.tabs.make(["a", "b"]))
        let visible: Set<String> = ["a", "b"]
        func apply(_ activate: String? = nil) {
            manager.apply(state, on: main, displays: [main], visible: visible, gap: 10, activate: activate)
        }
        apply()
        let plan = try XCTUnwrap(manager.plans[main.id])
        XCTAssertEqual(plan.tabs.count, 1)
        XCTAssertEqual(driver.frames["a"], CGRect(x: 10, y: 10, width: 1420, height: 792))
        XCTAssertEqual(driver.frames["a"], driver.frames["b"])
        XCTAssertEqual(driver.front, "a")
        state.layout.select("b")
        apply("b")
        XCTAssertEqual(driver.front, "b")
        XCTAssertEqual(driver.activated, ["b"])
        XCTAssertEqual(driver.writes, 2)
        state.remove("a")
        apply()
        XCTAssertEqual(driver.frames["a"], initial["a"])
        XCTAssertEqual(driver.frames["b"]?.height, 830)
        manager.restoreAll(displays: [main, side])
        XCTAssertEqual(initial, driver.frames)
    }

    @MainActor func testMinimizedAndFocusedWindowsReturnWithoutOverwritingOriginals() async {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        var state = ViewState(layout: Preset.columns.make(["a", "b"]))
        func apply(_ ids: Set<String>) {
            manager.apply(state, on: main, displays: [main], visible: ids, gap: 10)
        }
        apply(["a", "b"])
        let layout = driver.frames
        apply(["b"])
        XCTAssertEqual(driver.frames["a"], layout["a"])
        XCTAssertEqual(driver.frames["b"]?.width, 1420)
        apply(["a", "b"])
        XCTAssertEqual(driver.frames, layout)
        state.zoom = state.layout.node(for: "a")
        apply(["a", "b"])
        XCTAssertEqual(driver.frames["a"]?.width, 1420)
        XCTAssertEqual(driver.front, "a")
        state.zoom = nil
        apply(["a", "b"])
        XCTAssertEqual(driver.frames, layout)
        state.frame(["a"])
        apply(["b"])
        XCTAssertEqual(driver.frames["b"]?.width, 1420)
        manager.restoreAll(displays: [main])
        XCTAssertEqual(initial, driver.frames)
    }

    @MainActor func testFailedTabPlacementRetriesOnlyThatWindow() async {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        let state = ViewState(layout: Preset.tabs.make(["a", "b"]))
        driver.refuse = ["b"]
        func update() -> Set<String> {
            manager.apply(state, on: main, displays: [main], visible: ["a", "b"], gap: 10)
        }
        XCTAssertEqual(update(), ["b"])
        driver.refuse = []
        XCTAssertTrue(update().isEmpty)
        XCTAssertEqual(driver.attempts, ["a": 1, "b": 2])
        XCTAssertEqual(driver.frames["a"], driver.frames["b"])
    }

    @MainActor func testWindowsLeaveAndReturnOnceHoweverLongTheDrag() async throws {
        let driver = Driver(initial)
        let manager = Arrangement(driver)
        var state = ViewState(layout: Preset.tabs.make(["a", "b"]))
        let id = try XCTUnwrap(state.layout.rootID)
        func apply() { manager.apply(state, on: main, displays: [main], visible: ["a", "b"], gap: 10) }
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
            manager.preview(state, on: main, visible: ["a", "b"], gap: 10)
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
        let state = ViewState(layout: Preset.columns.make(["a", "b"]))
        func apply() -> Set<String> {
            manager.apply(state, on: main, displays: [main], visible: ["a", "b"], gap: 10)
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
        var state = ViewState(layout: Preset.tabs.make(["a", "b"]))
        let display = Display(id: "4k", name: "4K", frame: CGRect(x: 0, y: 0, width: 3840, height: 2160),
                              usable: CGRect(x: 0, y: 0, width: 3840, height: 2160))
        let node = try XCTUnwrap(state.layout.rootID)
        let outer = CGRect(x: 2071, y: 10, width: 1759, height: 2140)
        state.editGroup(node) { $0.place(outer, in: display.usable.insetBy(dx: 10, dy: 10)) }
        func apply() { manager.apply(state, on: display, displays: [display], visible: ["a","b"], gap: 10) }
        apply()
        let expected = CGRect(x: 2071, y: 10, width: 1759, height: 2102)
        let actual = CGRect(x: 2071, y: 10, width: 1759, height: 2118)
        XCTAssertEqual(driver.frames["a"], expected)
        driver.frames["b"] = actual
        state.layout.select("b")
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
        let state = ViewState(layout: Preset.tabs.make(["a", "b"]))
        let node = try XCTUnwrap(state.layout.rootID)
        manager.apply(state, on: main, displays: [main], visible: ["a","b"], gap: 10)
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
        let state = ViewState(layout: Preset.tabs.make(["a", "b"]))
        let node = try XCTUnwrap(state.layout.rootID)
        driver.minimumY["a"] = 32
        func apply() { manager.apply(state, on: main, displays: [main], visible: ["a", "b"], gap: 10) }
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
        let state = ViewState(layout: Preset.columns.make(["c"]))
        manager.apply(state, on: side, displays: [main, side], visible: ["c"], gap: 8)
        XCTAssertEqual(driver.frames["c"]?.minX, -1192)
        XCTAssertEqual(driver.frames["a"], initial["a"])
        manager.restoreAll(displays: [main])
        XCTAssertTrue(main.usable.contains(driver.frames["c"]!))
        XCTAssertEqual(driver.frames["c"]?.size, initial["c"]?.size)
        XCTAssertEqual([main, side].owner(of: initial["c"]!), side)
    }

    @MainActor func testFailedWindowReportedAndNeighboursStillArranged() async {
        let driver = Driver(initial)
        driver.refuse = ["b"]
        let manager = Arrangement(driver)
        let state = ViewState(layout: Preset.grid.make(["a", "b"]))
        let issues = manager.apply(state, on: main, displays: [main], visible: ["a", "b"], gap: 10)
        XCTAssertEqual(issues, ["b"])
        XCTAssertEqual(driver.frames["b"], initial["b"])
        XCTAssertNotEqual(driver.frames["a"], initial["a"])
    }

    @MainActor func testControlCenterDragSaveUndoAndURL() async throws {
        let store = MeldStore()
        let windows = store.visibleIDs
        store.arrange(.grid)
        let grid = store.state
        store.dock(windows[0], edge: .center, target: windows[1])
        XCTAssertEqual(store.state.layout.node(for: windows[0]), store.state.layout.node(for: windows[1]))
        store.perform(.nextTab)
        XCTAssertEqual(store.focused, windows[1])
        store.perform(.back)
        XCTAssertEqual(store.state, grid)
        store.perform(.forward)
        let projection = store.state.layout.render(in: main.usable)
        let first = try XCTUnwrap(projection.tiles.first { $0.active == windows[1] })
        store.frame(first.frame, projection: projection, activate: false)
        XCTAssertEqual(store.state.selection, Set(windows.prefix(2)))
        let snapshot = store.state
        store.external(MeldCommand(url: URL(string: "meld://save-view?n=3")!)!)
        store.perform(.floatAll)
        XCTAssertTrue(store.managed.isEmpty)
        store.external(MeldCommand(url: URL(string: "meld://view?n=3")!)!)
        XCTAssertEqual(store.state, snapshot)
        store.perform(.everything)
        XCTAssertNil(store.state.selection)
        let seam = try XCTUnwrap(store.state.layout.render(in: main.usable).seams.first)
        let before = store.state
        store.resize(seam.id, ratio: 0.4, finished: false)
        store.resize(seam.id, ratio: 0.3, finished: false)
        store.resize(seam.id, ratio: 0.25, finished: true)
        store.perform(.back)
        XCTAssertEqual(store.state, before)
    }

    func testRestorationRequiresAnUnambiguousMatchWithoutStoringTitles() throws {
        func item(_ id: String, _ title: String) -> ManagedWindow {
            ManagedWindow(id: id, pid: 123, bundleID: "test.meld", appName: "Test", title: title,
                          frame: main.usable, minimized: false, onScreen: true)
        }
        var saved = Desktop()
        saved.space.change { $0 = ViewState(layout: Preset.grid.make(["first"])) }
        saved.space.save(4)
        saved.remember([item("first", "private-test-title")])
        let data = try JSONEncoder().encode(saved)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private-test-title"))
        var copy = try JSONDecoder().decode(Desktop.self, from: data)
        copy.reconnect([item("new", "different")])
        XCTAssertEqual(copy.space.state.ids, ["first"])
        copy.reconnect([item("new", "private-test-title"), item("other", "private-test-title")])
        XCTAssertEqual(copy.space.state.ids, ["first"])
        copy.reconnect([item("new", "private-test-title")])
        XCTAssertEqual(copy.space.state.ids, ["new"])
        XCTAssertEqual(copy.space.views[4]?.state.ids, ["new"])
    }
}
