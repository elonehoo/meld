import AppKit
@testable import Meld
import MeldCore
import XCTest

final class DragTests: XCTestCase {
    func testShortTitleDragCanAcquireOptionAfterItStarts() {
        let frame = CGRect(x: 2054, y: 10, width: 1772, height: 2102)
        let start = CGPoint(x: 2265, y: 2100)
        let end = CGPoint(x: start.x - 21, y: start.y - 73)
        var drag = WindowDrag(id: "source", start: start, original: frame)
        drag.observe(end, frame: frame.offsetBy(dx: -21, dy: -73))
        XCTAssertTrue(drag.moving)
        XCTAssertFalse(drag.canMerge(dragMerge: true, requireOption: true, optionPressed: false))
        XCTAssertTrue(drag.canMerge(dragMerge: true, requireOption: true, optionPressed: true))
        let zone = MergeZone(display: CGRect(x: 0, y: 0, width: 3840, height: 2160),
                                target: frame, requiresOption: true)
        XCTAssertNil(zone.previewDrag(at: end, option: false))
        XCTAssertEqual(zone.previewDrag(at: end, option: true), end)
        XCTAssertFalse(drag.hovering("group", at: 1))
        XCTAssertTrue(drag.hovering("group", at: 1.4))
        XCTAssertFalse(drag.hovering(nil, at: 1.5))
    }

    func testHoverAdjustmentIsLimitedToEligibleScreenEdges() {
        let area = CGRect(x: -1440, y: -200, width: 1440, height: 900)
        let zone = MergeZone(display: area, target: area.insetBy(dx: 10, dy: 10), requiresOption: false)
        XCTAssertNil(zone.previewDrag(at: CGPoint(x: -5, y: 400), option: true))
        XCTAssertNil(zone.previewDrag(at: CGPoint(x: -550, y: 400), option: false))
        XCTAssertEqual(zone.previewDrag(at: CGPoint(x: -12, y: 680), option: false),
                       CGPoint(x: -40, y: 660))
        XCTAssertEqual(zone.previewDrag(at: CGPoint(x: -1428, y: -185), option: true),
                       CGPoint(x: -1400, y: -160))
    }

    func testOnlyModifyReleaseInsideConfirmedTargetWithRequiredModifier() {
        let release = MergeZone(display: CGRect(x: 0, y: 0, width: 3840, height: 2160),
                                   target: CGRect(x: 2058, y: 10, width: 1772, height: 2140),
                                   requiresOption: true)
        let end = CGPoint(x: 3829, y: 1450)
        XCTAssertNil(release.finalDrag(at: end, option: false))
        XCTAssertNil(release.finalDrag(at: CGPoint(x: 3831, y: 1450), option: true))
        XCTAssertEqual(release.finalDrag(at: end, option: true), CGPoint(x: 3740, y: 1450))
        let interior = CGPoint(x: 3079, y: 1380)
        XCTAssertEqual(release.finalDrag(at: interior, option: true), interior)
    }

    func testUnmodifiedInteriorDragAndAdjacentDisplayAreUntouched() {
        let screen = CGRect(x: -1440, y: -200, width: 1440, height: 900)
        let release = MergeZone(display: screen, target: screen.insetBy(dx: -20, dy: -20),
                                   requiresOption: false)
        XCTAssertNil(release.finalDrag(at: CGPoint(x: -600, y: 300), option: false))
        XCTAssertNil(release.finalDrag(at: CGPoint(x: 2, y: 250), option: true))
        XCTAssertEqual(release.finalDrag(at: CGPoint(x: -1435, y: 685), option: false),
                       CGPoint(x: -1340, y: 600))
        XCTAssertEqual(release.finalDrag(at: CGPoint(x: -10, y: -191), option: true),
                       CGPoint(x: -100, y: -100))
    }

    private let original = CGRect(x: 10, y: 10, width: 480, height: 300)
    private let down = CGPoint(x: 116, y: 294)
    private let point = CGPoint(x: 716, y: 254)

    func testStationaryPointerAfterWindowPositionCatchesUp() {
        var drag = WindowDrag(id: "A", start: down, original: original)
        drag.observe(point, frame: original)
        XCTAssertFalse(drag.moving)
        drag.observe(point, frame: original.offsetBy(dx: 600, dy: -40))
        XCTAssertTrue(drag.moving)
        XCTAssertFalse(drag.hovering("B", at: 2))
        XCTAssertFalse(drag.hovering("B", at: 2.30))
        XCTAssertTrue(drag.hovering("B", at: 2.40))
    }

    func testDwellMustStayOnSameTargetAndResetWhenLeaving() {
        var drag = WindowDrag(id: "A", start: down, original: original)
        drag.observe(point, frame: original.offsetBy(dx: 600, dy: -40))
        XCTAssertFalse(drag.hovering("B", at: 0))
        XCTAssertFalse(drag.hovering("C", at: 0.35))
        XCTAssertFalse(drag.hovering("C", at: 0.50))
        XCTAssertTrue(drag.hovering("C", at: 0.80))
        XCTAssertFalse(drag.hovering(nil, at: 0.85))
        XCTAssertFalse(drag.hovering("C", at: 0.90))
        XCTAssertTrue(drag.hovering("C", at: 1.30))
    }

    func testRejectUnmovedResizedOrUnrelatedWindows() {
        var drag = WindowDrag(id: "A", start: down, original: original)
        drag.observe(point, frame: nil)
        drag.observe(point, frame: original)
        drag.observe(point, frame: original.offsetBy(dx: 80, dy: -40))
        drag.observe(point, frame: original.offsetBy(dx: 600, dy: -40).insetBy(dx: 10, dy: 0))
        XCTAssertFalse(drag.moving)
        XCTAssertFalse(drag.hovering("B", at: 1))
        XCTAssertFalse(drag.hovering("B", at: 2))
    }

    func testAvoidRepeatedAXReadsDuringClicksAndConfirmedDrags() {
        var calls = 0
        func readFrame() -> CGRect {
            calls += 1
            return original.offsetBy(dx: 600, dy: -40)
        }
        var drag = WindowDrag(id: "A", start: down, original: original)
        drag.observe(down, frame: readFrame())
        XCTAssertEqual(calls, 0)
        drag.observe(point, frame: readFrame())
        drag.observe(point, frame: readFrame())
        XCTAssertEqual(calls, 1)
    }

    private func item(_ id: String, frame: CGRect) -> ManagedWindow {
        ManagedWindow(id: id, pid: 1, bundleID: id, appName: id, title: id,
                      frame: frame, minimized: false, onScreen: true)
    }

    private func plan(_ ids: [String]) -> Plan {
        var state = GroupState()
        state.merge(ids)
        return Plan(state: state, bounds: original, visible: Set(ids), inset: 0)
    }

    @MainActor func testCrossDisplayDropJoinsGroupImmediatelyUsingOnlyCachedWindows() throws {
        let suite = "com.elonehoo.Meld.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MeldStore(defaults: defaults)
        let left = Display.example.frame.offsetBy(dx: -Display.example.frame.width, dy: 0)
        let destination = Display(id: "left", name: "Left", frame: left, usable: left)
        store.displays = [.example, destination]
        let target = item("target", frame: original.offsetBy(dx: -500, dy: 0))
        let peer = item("peer", frame: target.frame)
        let dragged = ManagedWindow(id: "dragged", pid: 7, bundleID: "app", appName: "App", title: "Doc",
                                    frame: original, minimized: false, onScreen: true, tabTitles: ["Doc", "Doc 2"])
        let other = item("other", frame: original)
        store.windows = [dragged, target, peer, other]
        var desk = Desktop()
        desk.state.merge([target.id, peer.id])
        store.desktops = [destination.id: desk]
        let drag = WindowDrag(id: dragged.id, start: down, original: original)

        store.monitor.merge(drag, with: target.id, on: destination)

        XCTAssertEqual(store.selected, destination.id)
        XCTAssertEqual(store.managed, [target.id, peer.id, dragged.id])
        XCTAssertEqual(store.activeGroupTarget, dragged.id)
        XCTAssertEqual(store.available(on: .example), [other])
        XCTAssertEqual(store.windows, [dragged, target, peer, other])
    }

    func testEdgesAndCornersRemainResizableWithoutDragMerge() throws {
        let group = plan(["A", "B"])
        let frame = try XCTUnwrap(group.targets["A"])
        let points = [CGPoint(x: frame.minX - 7, y: frame.midY),
                      CGPoint(x: frame.maxX + 6, y: frame.midY),
                      CGPoint(x: frame.midX, y: frame.maxY + 6),
                      CGPoint(x: frame.midX, y: frame.minY - 6),
                      CGPoint(x: frame.minX + 2, y: frame.minY + 2),
                      CGPoint(x: frame.maxX - 2, y: frame.maxY - 2)]
        for start in points {
            var drag = try XCTUnwrap(WindowDrag.begin(at: start, windows: [item("A", frame: frame)],
                                                     plans: [group], dragMerge: false, current: { _ in nil }))
            let resized = frame.insetBy(dx: 32, dy: 18)
            drag.observe(start, frame: resized)
            XCTAssertNil(drag.liveFrame)
            drag.observe(point, frame: resized)
            XCTAssertEqual(drag.liveFrame, resized)
            XCTAssertFalse(drag.moving)
            drag.observe(start, frame: frame)
            XCTAssertEqual(drag.liveFrame, frame)
        }
    }

    func testFloatingWindowEdgeIsNotTrackedForResize() {
        let start = CGPoint(x: original.maxX, y: original.midY)
        XCTAssertNil(WindowDrag.begin(at: start, windows: [item("A", frame: original)],
                                      plans: [], dragMerge: true, current: { _ in nil }))
    }

    func testResizingNeverReachesThroughFrontWindow() throws {
        let group = plan(["behind", "peer"])
        let frame = try XCTUnwrap(group.targets["behind"])
        let top = item("front", frame: frame.insetBy(dx: -30, dy: -30))
        let behind = item("behind", frame: frame)
        let edge = CGPoint(x: frame.maxX - 2, y: frame.midY)
        XCTAssertNil(WindowDrag.begin(at: edge, windows: [top, behind], plans: [group],
                                      dragMerge: true, current: { _ in nil }))
        let drag = WindowDrag.begin(at: edge, windows: [behind, top], plans: [group],
                                    dragMerge: true, current: { _ in nil })
        XCTAssertEqual(drag?.id, behind.id)
    }

    func testGroupMovesAsOneWithDragMergeOff() throws {
        let group = plan(["A", "B"])
        let frame = try XCTUnwrap(group.targets["A"])
        let outdated = item("A", frame: frame.offsetBy(dx: 750, dy: 230))
        let start = CGPoint(x: frame.midX, y: frame.maxY - 20)
        var drag = try XCTUnwrap(WindowDrag.begin(at: start, windows: [outdated, item("B", frame: frame)],
                                                 plans: [group], dragMerge: false, current: { _ in frame }))
        XCTAssertEqual(drag.original, frame)
        XCTAssertEqual(drag.id, "A")
        XCTAssertEqual(drag.group, ["A", "B"])
        let moved = frame.offsetBy(dx: 66, dy: 0)
        drag.observe(CGPoint(x: start.x + 66, y: start.y), frame: moved)
        XCTAssertTrue(drag.moving)
        XCTAssertEqual(drag.liveFrame, moved)
        let further = frame.offsetBy(dx: 110, dy: 12)
        drag.observe(CGPoint(x: start.x + 110, y: start.y + 12), frame: further)
        XCTAssertEqual(drag.liveFrame, further)
        drag.observe(start, frame: frame)
        XCTAssertEqual(drag.liveFrame, frame)
        XCTAssertFalse(drag.canMerge(dragMerge: true, requireOption: false, optionPressed: false))
        XCTAssertFalse(drag.canMerge(dragMerge: true, requireOption: false, optionPressed: true))
    }

    func testContainerFollowsBeforeTheWindowLeavesIt() throws {
        let group = plan(["A", "B"])
        let frame = try XCTUnwrap(group.targets["A"])
        let start = CGPoint(x: frame.midX, y: frame.maxY - 50)
        func moving(in plans: [Plan], target: CGRect, by distance: CGFloat) throws -> Bool {
            var drag = try XCTUnwrap(WindowDrag.begin(at: start, windows: [item("A", frame: target)], plans: plans,
                                                      dragMerge: true, current: { _ in target }))
            drag.observe(CGPoint(x: start.x + distance, y: start.y), frame: target.offsetBy(dx: distance, dy: 0))
            return drag.moving
        }
        XCTAssertFalse(try moving(in: [group], target: frame, by: 2))
        XCTAssertTrue(try moving(in: [group], target: frame, by: 4))
        XCTAssertFalse(try moving(in: [], target: frame, by: 4))
        XCTAssertTrue(try moving(in: [], target: frame, by: 9))
    }

    func testOptionMovesOneGroupMemberToMergeElsewhere() throws {
        let group = plan(["A", "B"])
        let frame = try XCTUnwrap(group.targets["A"])
        let start = CGPoint(x: frame.midX, y: frame.maxY - 20)
        var drag = try XCTUnwrap(WindowDrag.begin(at: start, windows: [item("A", frame: frame)],
                                                 plans: [group], dragMerge: true, optionPressed: true, current: { _ in nil }))
        drag.observe(CGPoint(x: start.x + 66, y: start.y), frame: frame.offsetBy(dx: 66, dy: 0))
        XCTAssertTrue(drag.moving)
        XCTAssertNil(drag.liveFrame)
        XCTAssertFalse(drag.canMerge(dragMerge: true, requireOption: false, optionPressed: false))
        XCTAssertTrue(drag.canMerge(dragMerge: true, requireOption: false, optionPressed: true))
        XCTAssertFalse(drag.canMerge(dragMerge: false, requireOption: false, optionPressed: true))
    }

    func testPlainGroupMoveNeverMergesWhileFloatingWindowCan() throws {
        let group = plan(["A", "B"])
        let groupFrame = try XCTUnwrap(group.targets["A"])
        let groupStart = CGPoint(x: groupFrame.midX, y: groupFrame.maxY - 20)
        var groupDrag = try XCTUnwrap(WindowDrag.begin(at: groupStart, windows: [item("A", frame: groupFrame)],
                                                       plans: [group], dragMerge: true, current: { _ in nil }))
        let groupMoved = groupFrame.offsetBy(dx: 70, dy: 0)
        groupDrag.observe(CGPoint(x: groupStart.x + 70, y: groupStart.y), frame: groupMoved)
        XCTAssertTrue(groupDrag.moving)
        XCTAssertEqual(groupDrag.liveFrame, groupMoved)
        XCTAssertFalse(groupDrag.canMerge(dragMerge: true, requireOption: false, optionPressed: false))

        let floatStart = CGPoint(x: original.midX, y: original.maxY - 20)
        var floatDrag = try XCTUnwrap(WindowDrag.begin(at: floatStart, windows: [item("C", frame: original)],
                                                       plans: [group], dragMerge: true, current: { _ in nil }))
        floatDrag.observe(CGPoint(x: floatStart.x + 70, y: floatStart.y), frame: original.offsetBy(dx: 70, dy: 0))
        XCTAssertTrue(floatDrag.moving)
        XCTAssertNil(floatDrag.liveFrame)
        XCTAssertTrue(floatDrag.canMerge(dragMerge: true, requireOption: false, optionPressed: false))
        XCTAssertFalse(floatDrag.canMerge(dragMerge: true, requireOption: true, optionPressed: false))
        XCTAssertTrue(floatDrag.canMerge(dragMerge: true, requireOption: true, optionPressed: true))
    }

    func testContainerAimsAtWhereTheDraggedWindowWillBe() {
        let refresh = 1.0 / 60, size = CGSize(width: 700, height: 500)
        func window(_ x: CGFloat, _ y: CGFloat = 300) -> CGRect { CGRect(origin: CGPoint(x: x, y: y), size: size) }
        var forecast = DragForecast()
        XCTAssertEqual(forecast.aim(window(100), at: 0, refresh: refresh), window(100))
        XCTAssertEqual(forecast.aim(window(110), at: refresh, refresh: refresh), window(110))
        var time = refresh
        for step in 2...20 {
            time = Double(step) * refresh
            let aim = forecast.aim(window(100 + CGFloat(step) * 10, 300 - CGFloat(step) * 5), at: time, refresh: refresh)
            guard step > 4 else { continue }
            XCTAssertEqual(aim.minX, 100 + (CGFloat(step) + DragForecast.lead) * 10, accuracy: 1)
            XCTAssertEqual(aim.minY, 300 - (CGFloat(step) + DragForecast.lead) * 5, accuracy: 1)
            XCTAssertEqual(aim.size, size)
        }
        var aim = CGRect.zero
        for _ in 0..<4 { time += refresh; aim = forecast.aim(window(300, 200), at: time, refresh: refresh) }
        XCTAssertEqual(aim, window(300, 200))
    }

    func testContainerAimsAtWhereADraggedEdgeWillBe() {
        let refresh = 1.0 / 60
        var forecast = DragForecast()
        for step in 0..<20 {
            let distance = CGFloat(step) * 12
            let frame = CGRect(x: 100 + distance, y: 200 + distance / 2, width: 900 - distance, height: 700 - distance / 2)
            let aim = forecast.aim(frame, at: Double(step) * refresh, refresh: refresh)
            guard step > 4 else { continue }
            XCTAssertEqual(aim.minX, frame.minX + DragForecast.lead * 12, accuracy: 1)
            XCTAssertEqual(aim.minY, frame.minY + DragForecast.lead * 6, accuracy: 1)
            XCTAssertEqual(aim.maxX, 1000)
            XCTAssertEqual(aim.maxY, 900)
        }
    }

    func testForecastStartsOverAfterAPause() {
        let refresh = 1.0 / 60
        var forecast = DragForecast()
        let start = CGRect(x: 0, y: 0, width: 400, height: 300)
        for step in 0..<5 {
            _ = forecast.aim(start.offsetBy(dx: CGFloat(step) * 20, dy: 0), at: Double(step) * refresh, refresh: refresh)
        }
        let later = start.offsetBy(dx: 300, dy: 0)
        XCTAssertEqual(forecast.aim(later, at: 1, refresh: refresh), later)
    }
}
