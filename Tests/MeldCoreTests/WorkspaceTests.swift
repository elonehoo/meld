import CoreGraphics
import Foundation
import MeldCore
import XCTest

final class WorkspaceTests: XCTestCase {
    private let screen = CGRect(x: -1600, y: 80, width: 1600, height: 1000)
    private let names = ["A", "B", "C", "D"]

    func testAllPresetsAcceptLargeListsAndIgnoreDuplicateIDs() throws {
        let windows = (1...37).map { "Window \($0)" }
        for preset in Preset.allCases {
            XCTAssertTrue(preset.make([]).ids.isEmpty)
            XCTAssertEqual(preset.make(["A", "A"]).ids, ["A"])
            let layout = preset.make(windows + windows.reversed())
            let result = layout.render(in: screen)
            XCTAssertEqual(result.tiles.flatMap(\.windows).sorted(), windows.sorted(), preset.rawValue)
            XCTAssertEqual(result.tiles.count, preset == .tabs ? 1 : windows.count)
            XCTAssertEqual(result.seams.count, result.tiles.count - 1)
            for (index, tile) in result.tiles.enumerated() {
                XCTAssertTrue(screen.contains(tile.frame) && !tile.frame.isEmpty)
                XCTAssertFalse(result.tiles.prefix(index).contains { $0.frame.intersects(tile.frame) })
            }
            let frames = result.tiles.map(\.frame) + result.seams.map(\.frame)
            let area = frames.reduce(CGFloat.zero) { $0 + $1.width * $1.height }
            XCTAssertEqual(area, screen.width * screen.height, accuracy: 0.01)
            if preset == .tabs {
                let group = try XCTUnwrap(result.tiles.first)
                XCTAssertEqual(group.active, windows.first)
                XCTAssertEqual(group.windows, windows)
            }
        }
    }

    func testRowsAndColumnsReadInScreenOrder() {
        let windows = names + ["E"]
        let rows = Preset.rows.make(windows).render(in: screen, gap: 0).tiles
        XCTAssertEqual(rows.sorted { $0.frame.midY > $1.frame.midY }.map(\.active), windows)
        XCTAssertTrue(rows.allSatisfy { $0.frame.width == screen.width && $0.frame.height == 200 })
        let columns = Preset.columns.make(windows).render(in: screen, gap: 0).tiles
        XCTAssertEqual(columns.sorted { $0.frame.midX < $1.frame.midX }.map(\.active), windows)
        XCTAssertTrue(columns.allSatisfy { $0.frame.height == screen.height && $0.frame.width == 320 })
    }

    func testMainWindowPresetsKeepFirstWindowFullHeight() throws {
        for preset in [Preset.left, .right] {
            let tiles = preset.make(names).render(in: screen).tiles
            let primary = try XCTUnwrap(tiles.first { $0.active == "A" })
            XCTAssertEqual(primary.frame.height, screen.height)
            XCTAssertGreaterThan(primary.frame.width, screen.width / 2)
            if preset == .left {
                XCTAssertEqual(primary.frame.minX, screen.minX)
            } else {
                XCTAssertEqual(primary.frame.maxX, screen.maxX)
            }
            let secondary = tiles.filter { $0.active != "A" }.sorted { $0.frame.midY > $1.frame.midY }
            XCTAssertEqual(secondary.map(\.active), ["B", "C", "D"])
            XCTAssertEqual(Set(secondary.map { $0.frame.midX }).count, 1)
        }
    }

    func testDesktopStaysSeparateWhenDockingAndFloatingTabs() throws {
        var state = ViewState()
        state.dock("A", edge: .right)
        let desktop = try XCTUnwrap(state.layout.node(for: ViewState.desktop))
        state.dock("B", edge: .center)
        XCTAssertEqual(state.layout.windows(in: desktop), [ViewState.desktop])
        XCTAssertEqual(state.layout.node(for: "A"), state.layout.node(for: "B"))
        XCTAssertEqual(state.ids, ["A", "B"])
        state.dock("B", edge: .center, target: ViewState.desktop)
        XCTAssertEqual(state.ids, ["A"])
        state.remove("A")
        XCTAssertEqual(state, ViewState())

        state.dock("A", edge: .left, target: "previously-floating")
        XCTAssertEqual(state.layout.ids, ["A", "previously-floating"])
    }

    func testZoomFollowsOneLevelAtATimeAndHandlesMissingWindows() throws {
        var state = ViewState(layout: Preset.grid.make(names), preset: .grid)
        let root = try XCTUnwrap(state.layout.rootID)
        let left = try XCTUnwrap(state.child(towards: "A", hidden: []))
        XCTAssertEqual(Set(state.layout.windows(in: left)), ["A", "B"])
        state.zoom = left
        let a = try XCTUnwrap(state.child(towards: "A", hidden: []))
        XCTAssertEqual(a, state.layout.node(for: "A"))
        XCTAssertNil(state.child(towards: "D", hidden: []))
        state.zoom = a
        XCTAssertNil(state.child(towards: "A", hidden: []))
        XCTAssertEqual(state.visibleRoot(hidden: []), a)
        XCTAssertEqual(state.visibleRoot(hidden: ["A"]), left)
        XCTAssertEqual(state.visibleRoot(hidden: ["A", "B"]), root)
        XCTAssertEqual(state.zoom, a)
        state.remove("A")
        XCTAssertNil(state.zoom)
        XCTAssertNil(state.preset)
        state.zoom = state.layout.rootID
        state.normalize()
        XCTAssertNil(state.zoom)
    }

    func testHistoryNavigationNewBranchesAndNoOpEdits() {
        var workspace = Workspace()
        workspace.change(record: false) { $0 = ViewState(layout: Preset.columns.make(names)) }
        let original = workspace.state
        XCTAssertFalse(workspace.canGoBack)
        workspace.change { $0.zoom = $0.layout.node(for: "A") }
        let zoomed = workspace.state
        workspace.change { $0.remove("absent") }
        workspace.back()
        XCTAssertEqual(workspace.state, original)
        XCTAssertFalse(workspace.canGoBack)
        XCTAssertTrue(workspace.canGoForward)
        workspace.forward()
        XCTAssertEqual(workspace.state, zoomed)
        workspace.back()
        workspace.change { $0.remove("C") }
        XCTAssertFalse(workspace.canGoForward)
        workspace.forward()
        XCTAssertEqual(workspace.state.ids, ["A", "B", "D"])
        workspace.back()
        workspace.back()
        XCTAssertEqual(workspace.state, original)
    }

    func testHistoryRetainsOnlyLastSixtyChanges() {
        var workspace = Workspace()
        for i in 1...65 {
            workspace.change { $0 = ViewState(layout: Preset.tabs.make([String(i)])) }
        }
        for _ in 0..<60 { workspace.back() }
        XCTAssertFalse(workspace.canGoBack)
        XCTAssertEqual(workspace.state.ids, ["5"])
        for _ in 0..<60 { workspace.forward() }
        XCTAssertFalse(workspace.canGoForward)
        XCTAssertEqual(workspace.state.ids, ["65"])
    }

    func testSavingRenamingRestoringAndRelaunching() throws {
        var workspace = Workspace()
        workspace.save(1)
        XCTAssertTrue(workspace.views.isEmpty)
        workspace.change { $0 = ViewState(layout: Preset.tabs.make(names), preset: .tabs) }
        workspace.save(0)
        workspace.save(10)
        XCTAssertTrue(workspace.views.isEmpty)
        workspace.save(1)
        workspace.views[1]?.name = "工作"
        workspace.change { $0.layout.select("C") }
        workspace.save(1)
        XCTAssertEqual(workspace.views[1]?.name, "工作")
        workspace.change { $0 = ViewState(layout: Preset.grid.make(names), preset: .grid) }
        workspace.change { $0.zoom = $0.layout.node(for: "D") }
        workspace.save(9)
        XCTAssertTrue(workspace.canGoBack)

        let json = try JSONEncoder().encode(workspace)
        var reopened = try JSONDecoder().decode(Workspace.self, from: json)
        XCTAssertEqual(reopened.views, workspace.views)
        XCTAssertEqual(reopened.state, workspace.state)
        XCTAssertFalse(reopened.canGoBack || reopened.canGoForward)
        let saved = try XCTUnwrap(reopened.views[1])
        reopened.change { $0 = saved.state }
        XCTAssertEqual(reopened.state.layout.render(in: screen).tiles.first?.active, "C")
        reopened.back()
        XCTAssertEqual(reopened.state, workspace.state)
    }

    func testReconnectUpdatesSavedViewsPastAndFuture() {
        var workspace = Workspace()
        workspace.change { $0 = ViewState(layout: Preset.grid.make(names)) }
        workspace.save(2)
        workspace.change { $0.remove("B") }
        workspace.change { $0.remove("C") }
        workspace.back()
        workspace.reconnect(["A": "new-A", "B": "new-B"])
        XCTAssertEqual(Set(workspace.state.ids), ["new-A", "C", "D"])
        XCTAssertEqual(Set(workspace.views[2]?.state.ids ?? []), ["new-A", "new-B", "C", "D"])
        workspace.back()
        XCTAssertEqual(workspace.state, workspace.views[2]?.state)
        workspace.forward()
        workspace.forward()
        XCTAssertEqual(Set(workspace.state.ids), ["new-A", "D"])
    }

    func testFrameCanSpanTwoBranchesWithoutChangingLayout() throws {
        let layout = Preset.grid.make(names)
        var state = ViewState(layout: layout, zoom: layout.node(for: "B"))
        state.frame(["A", "D", "absent"])
        XCTAssertNil(state.zoom)
        XCTAssertEqual(state.selection, ["A", "D"])
        XCTAssertEqual(state.outsideFrame, ["B", "C"])
        let frame = state.layout.render(in: screen, hidden: state.outsideFrame)
        XCTAssertEqual(Set(frame.tiles.map(\.active)), ["A", "D"])
        XCTAssertEqual(frame.seams.count, 1)
        XCTAssertEqual(state.layout, layout)
        let saved = try JSONEncoder().encode(state)
        state = try JSONDecoder().decode(ViewState.self, from: saved)
        state.reconnect(["A": "new-A", "B": "new-B"])
        XCTAssertEqual(state.selection, ["new-A", "D"])
        XCTAssertEqual(state.outsideFrame, ["new-B", "C"])
        state.frame(Set(state.ids))
        XCTAssertNil(state.selection)
        XCTAssertTrue(state.outsideFrame.isEmpty)
    }

    func testRemovingTheLastFramedWindowOrDockingRestoresTheOverview() {
        var state = ViewState(layout: Preset.grid.make(names))
        state.frame(["A"])
        state.remove("A")
        XCTAssertNil(state.selection)
        XCTAssertTrue(state.outsideFrame.isEmpty)
        state.frame(["B"])
        state.dock("A", edge: .top, target: "B")
        XCTAssertNil(state.selection)
        XCTAssertEqual(Set(state.ids), Set(names))
    }

    func testGridNeighboursInAllDirections() throws {
        let layout = Preset.grid.make(names)
        let result = layout.render(in: screen)
        let a = try XCTUnwrap(layout.node(for: "A"))
        let d = try XCTUnwrap(layout.node(for: "D"))
        XCTAssertEqual(result.neighbour(of: a, edge: .right)?.active, "C")
        XCTAssertEqual(result.neighbour(of: a, edge: .bottom)?.active, "B")
        XCTAssertEqual(result.neighbour(of: d, edge: .left)?.active, "B")
        XCTAssertEqual(result.neighbour(of: d, edge: .top)?.active, "C")
        XCTAssertNil(result.neighbour(of: a, edge: .left))
        XCTAssertNil(result.neighbour(of: a, edge: .top))
        XCTAssertNil(result.neighbour(of: a, edge: .center))
        XCTAssertNil(result.neighbour(of: UUID(), edge: .right))
        let hidden = layout.render(in: screen, hidden: ["C"])
        XCTAssertEqual(hidden.neighbour(of: a, edge: .right)?.active, "D")
    }

    func testDropRegionsAndPreviewsUseDisplayCoordinates() {
        let samples: [(CGPoint, DockEdge, CGRect)] = [
            (CGPoint(x: -1580, y: 580), .left, CGRect(x: -1600, y: 80, width: 800, height: 1000)),
            (CGPoint(x: -20, y: 580), .right, CGRect(x: -800, y: 80, width: 800, height: 1000)),
            (CGPoint(x: -800, y: 1070), .top, CGRect(x: -1600, y: 580, width: 1600, height: 500)),
            (CGPoint(x: -800, y: 90), .bottom, CGRect(x: -1600, y: 80, width: 1600, height: 500)),
            (CGPoint(x: -800, y: 580), .center, screen)
        ]
        for (point, edge, expected) in samples {
            XCTAssertEqual(DockEdge.region(at: point, in: screen), edge)
            XCTAssertEqual(edge.preview(in: screen), expected)
        }
        let inset = CGPoint(x: -1280, y: 580)
        XCTAssertEqual(DockEdge.region(at: inset, in: screen), .left)
        XCTAssertEqual(DockEdge.region(at: inset, in: screen, fraction: 0.1), .center)
    }
}
