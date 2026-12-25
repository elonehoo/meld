import AppKit
@testable import Meld
import MeldCore
import XCTest

final class GroupTests: XCTestCase {
    let area = CGRect(x: -1500, y: 80, width: 1500, height: 960)
    let frame = CGRect(x: -1340, y: 170, width: 960, height: 680)

    func testPositionRestoresOnAnotherDisplayAndAfterZoom() throws {
        var view = ViewState(layout: Preset.tabs.make(["a", "b"]))
        let node = try XCTUnwrap(view.layout.rootID)
        view.editGroup(node) { $0.place(frame, in: area) }
        XCTAssertEqual(view.project(in: area).tiles.first?.frame, frame)
        view.zoom = node
        view.normalize()
        XCTAssertEqual(view.project(in: area).tiles.first?.frame, area)
        view.zoom = nil
        let duplicate = try JSONDecoder().decode(ViewState.self, from: JSONEncoder().encode(view))
        XCTAssertEqual(duplicate.project(in: area).tiles.first?.frame, frame)
        let small = CGRect(x: 50, y: 5, width: 750, height: 480)
        XCTAssertEqual(duplicate.project(in: small).tiles.first?.frame, CGRect(x: 130, y: 50, width: 480, height: 340))
    }

    func testSwitchingTabsKeepsOuterAndInnerFramesConstant() throws {
        var state = ViewState(layout: Preset.tabs.make(["a", "b", "c"]))
        let id = try XCTUnwrap(state.layout.rootID)
        state.editGroup(id) { $0.place(frame, in: area) }
        func plan() -> Plan { Plan(state: state, bounds: area, visible: Set(state.ids), gap: 0) }
        let a = plan()
        state.layout.select("b")
        let b = plan()
        XCTAssertEqual(a.groups, b.groups)
        XCTAssertEqual(a.targets, b.targets)
        XCTAssertEqual(b.active, ["b"])
        XCTAssertEqual(a.targets["a"], GroupFrame.content(in: frame))
        XCTAssertEqual(a.targets["a"], b.targets["b"])
        XCTAssertEqual(GroupFrame.enclosing(try XCTUnwrap(a.targets["a"])), frame)
    }

    func testMinimizedCompanionLeavesContainerInPlace() throws {
        var state = ViewState(layout: Preset.tabs.make(["a", "b"]))
        let id = try XCTUnwrap(state.layout.rootID)
        state.editGroup(id) {
            $0.place(frame, in: area)
            $0.pair = ["a", "b"]
            $0.split = 0.43
        }
        let partial = Plan(state: state, bounds: area, visible: ["b"], gap: 0)
        XCTAssertEqual(partial.active, ["b"])
        XCTAssertEqual(partial.groups[id]?.outer, frame)
        XCTAssertNil(partial.groups[id]?.divider)
        XCTAssertEqual(partial.targets["b"], GroupFrame.content(in: frame))
        let full = Plan(state: state, bounds: area, visible: ["a", "b"], gap: 0)
        XCTAssertEqual(full.groups[id]?.outer, frame)
        XCTAssertNotNil(full.groups[id]?.divider)
        XCTAssertEqual(Set(full.active), ["a", "b"])
    }

    func testPairResizesTogetherAndSurvivesReconnect() throws {
        var state = ViewState(layout: Preset.tabs.make(["a", "b", "c"]))
        let id = try XCTUnwrap(state.layout.rootID)
        state.editGroup(id) { group in
            group.place(frame, in: area)
            group.pair = ["a", "b"]
            group.split = 0.35
        }
        func plan(excluding: Set<String> = []) -> Plan {
            Plan(state: state, bounds: area, visible: Set(state.ids).subtracting(excluding), gap: 0)
        }
        let group = try XCTUnwrap(plan().groups[id])
        let left = try XCTUnwrap(group.panes["a"]), right = try XCTUnwrap(group.panes["b"])
        XCTAssertEqual(left.width / (left.width + right.width), 0.35, accuracy: 0.001)
        XCTAssertEqual(right.minX - left.maxX, GroupFrame.gutter)
        XCTAssertEqual(left.union(right), group.content)
        state.layout.select("c")
        XCTAssertEqual(Set(plan().active), ["a", "c"])
        XCTAssertEqual(plan().targets["c"], right)
        state.reconnect(["a": "new", "c": "newer"])
        XCTAssertEqual(Set(plan().active), ["new", "newer"])
        XCTAssertEqual(Set(plan(excluding: ["new"]).active), ["b", "newer"])
        state.remove("new")
        XCTAssertNil(state.groups?[id]?.split)
        state.remove("newer")
        XCTAssertNil(state.groups)
    }

    func testAppsAreAsWideAsTheContainerAndEndWithIt() throws {
        var state = ViewState(layout: Preset.tabs.make(["a", "b"]))
        let id = try XCTUnwrap(state.layout.rootID)
        for split in [false, true] {
            state.editGroup(id) {
                $0.place(frame, in: area)
                if split { $0.pair = ["a", "b"]; $0.split = 0.4 }
            }
            let group = try XCTUnwrap(Plan(state: state, bounds: area, visible: ["a", "b"], gap: 0).groups[id])
            let apps = group.panes.values.reduce(CGRect.null) { $0.union($1) }
            XCTAssertEqual(apps.union(group.strip), group.outer)
            XCTAssertEqual(apps.width, group.outer.width)
            XCTAssertEqual(apps.minY, group.outer.minY)
            XCTAssertEqual(apps.maxY, group.strip.minY)
        }
    }

    func testGripsCoverTheEdgesAndTheDividerAndLittleOfTheApps() throws {
        for split in [false, true] {
            var state = ViewState(layout: Preset.tabs.make(["a", "b"]))
            let id = try XCTUnwrap(state.layout.rootID)
            state.editGroup(id) {
                $0.place(frame, in: area)
                if split { $0.pair = ["a", "b"]; $0.split = 0.4 }
            }
            let group = try XCTUnwrap(Plan(state: state, bounds: area, visible: ["a", "b"], gap: 0).groups[id])
            XCTAssertEqual(group.divider != nil, split)
            let whole = group.outer.insetBy(dx: -GroupFrame.reach, dy: -GroupFrame.reach)
            let free = group.outer.insetBy(dx: GroupFrame.hold, dy: GroupFrame.hold)
            var missed = [CGPoint](), blocked = [CGPoint](), unmarked = [CGPoint]()
            for x in stride(from: whole.minX + 0.5, to: whole.maxX, by: 3) {
                for y in stride(from: whole.minY + 0.5, to: whole.maxY, by: 3) {
                    let point = CGPoint(x: x, y: y)
                    let covered = group.grips.contains { $0.contains(point) }
                    let divider = group.divider?.contains(point) == true
                    // A corner reaches a little further in than an edge.
                    let corner = min(x - group.outer.minX, group.outer.maxX - x) < GroupFrame.corner &&
                        min(y - group.outer.minY, group.outer.maxY - y) < GroupFrame.corner
                    if divider || !free.contains(point) {
                        if !covered { missed.append(point) }
                    } else if covered && !corner {
                        blocked.append(point)
                    }
                    // What takes the pointer must also know what to do with it.
                    if covered && !divider && !Rim.allCases.contains(where: { $0.area(in: group.outer).contains(point) }) {
                        unmarked.append(point)
                    }
                }
            }
            XCTAssertEqual(missed, [])
            XCTAssertEqual(blocked, [])
            XCTAssertEqual(unmarked, [])
        }
    }

    func testRimsKeepTheOppositeEdgeFixed() {
        let minimum = CGSize(width: 300, height: 180)
        for edge in Rim.allCases {
            let rect = edge.resize(frame, by: CGPoint(x: 100, y: 54), minimum: minimum)
            XCTAssertEqual(rect.minX, frame.minX + (edge.left ? 100 : 0))
            XCTAssertEqual(rect.maxX, frame.maxX + (edge.right ? 100 : 0))
            XCTAssertEqual(rect.minY, frame.minY + (edge.bottom ? 54 : 0))
            XCTAssertEqual(rect.maxY, frame.maxY + (edge.top ? 54 : 0))
        }
        let result = Rim.bottomLeft.resize(frame, by: CGPoint(x: 2048, y: 900), minimum: minimum)
        XCTAssertEqual(result.size, minimum)
        XCTAssertEqual(result.maxY, frame.maxY)
        XCTAssertEqual(result.maxX, frame.maxX)
    }

    func testNativeResizeModifiesOnlySharedSeams() throws {
        var view = ViewState(layout: Preset.columns.make(["a", "b", "c"]))
        let first = view.project(in: area)
        let tile = try XCTUnwrap(first.tiles.first)
        let resized = CGRect(origin: tile.frame.origin, size: CGSize(width: tile.frame.width + 30, height: tile.frame.height))
        view.resizeAdjacent(tile: tile.frame, original: tile.frame, actual: resized, seams: first.seams)
        let second = view.project(in: area)
        XCTAssertEqual(second.tiles[0].frame, resized)
        XCTAssertEqual(second.tiles[1].frame.minX, first.tiles[1].frame.minX + 30)
        XCTAssertEqual(second.tiles[2].frame, first.tiles[2].frame)
    }

    func testExistingLayoutsDecodeWithoutGroupState() throws {
        let old = ViewState(layout: Preset.tabs.make(["1", "2"]))
        let encoded = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("groups"))
        let copy = try JSONDecoder().decode(ViewState.self, from: encoded)
        XCTAssertEqual(copy, old)
        XCTAssertEqual(copy.project(in: area).tiles.first?.frame, area)
    }
}
