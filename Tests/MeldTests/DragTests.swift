import AppKit
@testable import Meld
import MeldCore
import XCTest

final class DragTests: XCTestCase {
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

    func testDwellMustStayOnSameTargetAndResetAtEdges() {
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
        Plan(state: ViewState(layout: Preset.tabs.make(ids)), bounds: original,
             visible: Set(ids), gap: 0)
    }

    func testEdgesAndCornersRemainResizableWithoutDocking() throws {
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
                                                     plans: [group], docking: false, current: { _ in nil }))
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

    func testSingleDockedWindowAndResizeThreshold() throws {
        let single = plan(["A"])
        let start = CGPoint(x: original.maxX, y: original.midY)
        var drag = try XCTUnwrap(WindowDrag.begin(at: start, windows: [item("A", frame: original)],
                                                 plans: [single], docking: false, current: { _ in nil }))
        drag.observe(point, frame: original.insetBy(dx: 1, dy: 0))
        XCTAssertNil(drag.liveFrame)
        let resized = original.insetBy(dx: 6, dy: 0)
        drag.observe(point, frame: resized)
        drag.observe(point, frame: nil)
        XCTAssertEqual(drag.liveFrame, resized)
        XCTAssertNil(WindowDrag.begin(at: start, windows: [item("A", frame: original)],
                                      plans: [], docking: true, current: { _ in nil }))
    }

    func testResizingNeverReachesThroughFrontWindow() {
        let single = plan(["behind"])
        let top = item("front", frame: original.insetBy(dx: -30, dy: -30))
        let behind = item("behind", frame: original)
        let edge = CGPoint(x: original.maxX - 2, y: original.midY)
        XCTAssertNil(WindowDrag.begin(at: edge, windows: [top, behind], plans: [single],
                                      docking: true, current: { _ in nil }))
        let drag = WindowDrag.begin(at: edge, windows: [behind, top], plans: [single],
                                    docking: true, current: { _ in nil })
        XCTAssertEqual(drag?.id, behind.id)
    }

    func testNewlyDockedGroupMovesAsOneWithDockingOff() throws {
        let group = plan(["A", "B"])
        let frame = try XCTUnwrap(group.targets["A"])
        let outdated = item("A", frame: frame.offsetBy(dx: 750, dy: 230))
        let start = CGPoint(x: frame.midX, y: frame.maxY - 20)
        var drag = try XCTUnwrap(WindowDrag.begin(at: start, windows: [outdated, item("B", frame: frame)],
                                                 plans: [group], docking: false, current: { _ in frame }))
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
        XCTAssertFalse(drag.canDock(docking: true, requireOption: false, optionPressed: false))
        XCTAssertFalse(drag.canDock(docking: true, requireOption: false, optionPressed: true))
    }

    func testOptionMovesOneGroupMemberWithoutLiveChanges() throws {
        let group = plan(["A", "B"])
        let frame = try XCTUnwrap(group.targets["A"])
        let start = CGPoint(x: frame.midX, y: frame.maxY - 20)
        var drag = try XCTUnwrap(WindowDrag.begin(at: start, windows: [item("A", frame: frame)],
                                                 plans: [group], docking: true, optionPressed: true, current: { _ in nil }))
        drag.observe(CGPoint(x: start.x + 66, y: start.y), frame: frame.offsetBy(dx: 66, dy: 0))
        XCTAssertTrue(drag.moving)
        XCTAssertNil(drag.liveFrame)
        XCTAssertFalse(drag.canDock(docking: true, requireOption: false, optionPressed: false))
        XCTAssertTrue(drag.canDock(docking: true, requireOption: false, optionPressed: true))
        XCTAssertFalse(drag.canDock(docking: false, requireOption: false, optionPressed: true))
    }

    func testPlainGroupMoveNeverDocksAndSingleWindowStillCan() throws {
        for ids in [["A", "B"], ["A"]] {
            let plan = plan(ids)
            let frame = try XCTUnwrap(plan.targets["A"])
            let start = CGPoint(x: frame.midX, y: frame.maxY - 20)
            var drag = try XCTUnwrap(WindowDrag.begin(at: start, windows: [item("A", frame: frame)],
                                                     plans: [plan], docking: true, current: { _ in nil }))
            drag.observe(start, frame: frame)
            XCTAssertFalse(drag.moving)
            XCTAssertNil(drag.liveFrame)
            let moved = frame.offsetBy(dx: 70, dy: 0)
            drag.observe(CGPoint(x: start.x + 70, y: start.y), frame: moved)
            XCTAssertTrue(drag.moving)
            XCTAssertEqual(drag.liveFrame, ids.count > 1 ? moved : nil)
            XCTAssertEqual(drag.canDock(docking: true, requireOption: false, optionPressed: false), ids.count == 1)
        }
    }
}
