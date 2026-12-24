import XCTest
import MeldCore

final class MergeTests: XCTestCase {
    func testMergeOnlySelectedTabsAcrossGroups() throws {
        var state = ViewState(layout: Preset.columns.make(["a", "b", "c"]))
        state.dock("d", edge: .center, target: "a")
        state.dock("e", edge: .center, target: "b")
        state.zoom = state.layout.node(for: "d")
        state.merge(["d", "e", "f", "d"])
        let group = try XCTUnwrap(state.layout.node(for: "d"))
        XCTAssertEqual(state.layout.windows(in: group), ["d", "e", "f"])
        XCTAssertNil(state.zoom)
        XCTAssertEqual(Set(state.ids), ["a", "b", "c", "d", "e", "f"])
        for id in ["a", "b", "c"] {
            XCTAssertEqual(state.layout.windows(in: try XCTUnwrap(state.layout.node(for: id))), [id])
        }
    }

    func testMergingInPlaceKeepsExistingLayoutAndUndo() throws {
        var space = Workspace()
        space.change { $0 = ViewState(layout: Preset.columns.make(["a", "b"])) }
        let before = space.state
        space.change { $0.merge(["new", "b"]) }
        let node = try XCTUnwrap(space.state.layout.node(for: "b"))
        XCTAssertEqual(node, before.layout.node(for: "b"))
        let result = space.state.layout.render(in: CGRect(x: 0, y: 0, width: 1080, height: 720))
        XCTAssertEqual(result.tiles.count, 2)
        XCTAssertEqual(result.tiles.first { $0.id == node }?.active, "new")
        space.back()
        XCTAssertEqual(space.state, before)
    }

    func testRepeatedIDAndDesktopAreNotAdditionalWindows() {
        var state = ViewState()
        state.merge(["A", "A", ViewState.desktop])
        XCTAssertEqual(state, ViewState())
        state.merge(["A", "B"])
        XCTAssertEqual(state.preset, .tabs)
        XCTAssertEqual(state.layout.node(for: "A"), state.layout.node(for: "B"))
    }
}
