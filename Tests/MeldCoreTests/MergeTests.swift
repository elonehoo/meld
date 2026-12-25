import CoreGraphics
import Foundation
import MeldCore
import XCTest

final class MergeTests: XCTestCase {
    private let screen = CGRect(x: -1600, y: 80, width: 1600, height: 1000)

    func testMergeCreatesMultipleIndependentGroupsAndDissolvesSingleRemnants() throws {
        var state = GroupState()
        let first = try XCTUnwrap(state.merge(["a", "b", "c"], frame: CGRect(x: -1500, y: 120, width: 700, height: 600), in: screen))
        let second = try XCTUnwrap(state.merge(["d", "e"], frame: CGRect(x: -750, y: 120, width: 700, height: 600), in: screen))
        XCTAssertEqual(state.groups.count, 2)
        XCTAssertEqual(state.group(id: first)?.windows, ["a", "b", "c"])
        XCTAssertEqual(state.group(id: first)?.active, "a")
        XCTAssertEqual(state.group(id: second)?.windows, ["d", "e"])

        // Extracting "c" from [a, b, c] and "d" from [d, e] keeps [a, b], dissolves [e], creates [c, d].
        let third = try XCTUnwrap(state.merge(["c", "d", "f", "c"]))
        XCTAssertEqual(state.groups.count, 2)
        XCTAssertEqual(state.group(id: first)?.windows, ["a", "b"])
        XCTAssertNil(state.group(id: second))
        XCTAssertEqual(state.group(id: third)?.windows, ["c", "d", "f"])
        XCTAssertEqual(state.group(id: third)?.active, "c")
        XCTAssertNil(state.groupID(for: "e"))
    }

    func testMergeReusesAnchorGroupAndFrameWhenAllMembersAreIncluded() throws {
        var state = GroupState()
        let frame = CGRect(x: -1400, y: 160, width: 820, height: 640)
        let original = try XCTUnwrap(state.merge(["a", "b"], frame: frame, in: screen))
        let merged = try XCTUnwrap(state.merge(["a", "b", "c"]))
        XCTAssertEqual(merged, original)
        XCTAssertEqual(state.group(id: original)?.windows, ["a", "b", "c"])
        XCTAssertEqual(state.group(id: original)?.placed(in: screen), frame)
    }

    func testAttachCreatesGroupOnFloatingTargetOrAppendsToExistingGroup() throws {
        var state = GroupState()
        let targetFrame = CGRect(x: -1300, y: 200, width: 900, height: 600)
        let id = try XCTUnwrap(state.attach("b", to: "a", frame: targetFrame, in: screen))
        XCTAssertEqual(state.group(id: id)?.windows, ["a", "b"])
        XCTAssertEqual(state.group(id: id)?.active, "b")
        XCTAssertEqual(state.group(id: id)?.placed(in: screen), targetFrame)

        let same = try XCTUnwrap(state.attach("c", to: "a"))
        XCTAssertEqual(same, id)
        XCTAssertEqual(state.group(id: id)?.windows, ["a", "b", "c"])
        XCTAssertEqual(state.group(id: id)?.active, "c")
        XCTAssertEqual(state.group(id: id)?.placed(in: screen), targetFrame)

        // Attaching an existing member just selects it.
        XCTAssertEqual(state.attach("a", to: "c"), id)
        XCTAssertEqual(state.group(id: id)?.windows, ["a", "b", "c"])
        XCTAssertEqual(state.group(id: id)?.active, "a")
    }

    func testRemoveAndDissolveHandleTwoWindowAndThreeWindowGroups() throws {
        var state = GroupState()
        let id = try XCTUnwrap(state.merge(["a", "b", "c"]))
        state.select("b")
        state.remove("b")
        XCTAssertEqual(state.group(id: id)?.windows, ["a", "c"])
        XCTAssertEqual(state.group(id: id)?.active, "c")
        // Removing one of two remaining windows dissolves the group.
        state.remove("a")
        XCTAssertTrue(state.groups.isEmpty)

        let another = try XCTUnwrap(state.merge(["x", "y", "z"]))
        state.dissolve(another)
        XCTAssertTrue(state.groups.isEmpty)
    }

    func testRepeatedIDOrSingleWindowDoesNotCreateGroup() {
        var state = GroupState()
        XCTAssertNil(state.merge(["A"]))
        XCTAssertNil(state.merge(["A", "A"]))
        XCTAssertNil(state.attach("A", to: "A"))
        XCTAssertEqual(state, GroupState())
    }

    func testReorderingTabsPreservesSelectionSplitPairOrderAndPersistence() throws {
        var state = GroupState()
        let id = try XCTUnwrap(state.merge(["A", "B", "C", "D"]))
        state.select("B")
        state.editGroup(id) {
            $0.pair = ["A", "B"]
            $0.split = 0.45
        }
        state.moveTab("D", to: "B")
        XCTAssertEqual(state.group(id: id)?.windows, ["A", "D", "B", "C"])
        XCTAssertEqual(state.group(id: id)?.active, "B")
        XCTAssertEqual(state.group(id: id)?.pair, ["A", "B"])

        state.moveTab("B", to: "A")
        XCTAssertEqual(state.group(id: id)?.windows, ["B", "A", "D", "C"])
        XCTAssertEqual(state.group(id: id)?.pair, ["B", "A"])

        // Cross-group move is a no-op.
        _ = state.merge(["E", "F"])
        let before = state
        state.moveTab("A", to: "E")
        state.moveTab("A", to: "A")
        state.moveTab("missing", to: "A")
        XCTAssertEqual(state, before)

        let data = try JSONEncoder().encode(state)
        let restored = try JSONDecoder().decode(GroupState.self, from: data)
        XCTAssertEqual(restored, state)
    }

    func testReconnectHandlesSimultaneousSwapsAndDeduplication() throws {
        var state = GroupState()
        let ab = try XCTUnwrap(state.merge(["A", "B", "C"]))
        let de = try XCTUnwrap(state.merge(["D", "E"]))
        state.editGroup(ab) { $0.pair = ["A", "B"]; $0.split = 0.4 }
        state.reconnect(["A": "B", "B": "A", "D": "F"])
        XCTAssertEqual(state.group(id: ab)?.windows, ["B", "A", "C"])
        XCTAssertEqual(state.group(id: ab)?.active, "B")
        XCTAssertEqual(state.group(id: ab)?.pair, ["B", "A"])
        XCTAssertEqual(state.group(id: de)?.windows, ["F", "E"])

        // Collapsing both members of a group onto one existing ID dissolves it cleanly.
        state.reconnect(["F": "C", "E": "C"])
        XCTAssertNil(state.group(id: de))
        XCTAssertEqual(state.group(id: ab)?.windows, ["B", "A", "C"])
    }

    func testPersistenceRejectsCorruptGroups() throws {
        let single = #"{"groups":[{"id":"00000000-0000-0000-0000-000000000001","windows":["A"],"active":"A","zoomed":false}]}"#
        XCTAssertThrowsError(try JSONDecoder().decode(GroupState.self, from: Data(single.utf8)))
        let badActive = #"{"groups":[{"id":"00000000-0000-0000-0000-000000000001","windows":["A","B"],"active":"C","zoomed":false}]}"#
        XCTAssertThrowsError(try JSONDecoder().decode(GroupState.self, from: Data(badActive.utf8)))
        let duplicateAcross = """
        {"groups":[
          {"id":"00000000-0000-0000-0000-000000000001","windows":["A","B"],"active":"A","zoomed":false},
          {"id":"00000000-0000-0000-0000-000000000002","windows":["B","C"],"active":"B","zoomed":false}
        ]}
        """
        XCTAssertThrowsError(try JSONDecoder().decode(GroupState.self, from: Data(duplicateAcross.utf8)))
    }
}
