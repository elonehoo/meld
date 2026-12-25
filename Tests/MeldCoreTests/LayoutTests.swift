import CoreGraphics
import XCTest
import MeldCore

final class LayoutTests: XCTestCase {
    private let screen = CGRect(x: -1200, y: 100, width: 1200, height: 800)

    func testFirstAndLastWindow() throws {
        var layout = Layout()
        XCTAssertEqual(layout.render(in: screen), LayoutResult())
        layout.dock("A", at: .center)
        let a = try XCTUnwrap(layout.rootID)
        XCTAssertEqual(layout.node(for: "A"), a)
        XCTAssertEqual(layout.render(in: screen).frames, [a: screen])
        XCTAssertTrue(layout.children(of: a).isEmpty)
        XCTAssertNil(layout.parent(of: a))
        let before = layout
        layout.dock("A", at: .top)
        layout.remove("absent")
        layout.select("absent")
        layout.resize(a, ratio: 0.1)
        XCTAssertEqual(layout, before)
        layout.remove("A")
        XCTAssertEqual(layout, Layout())
        XCTAssertFalse(layout.contains(a))
    }

    func testLeftAndTopSplitInAppKitCoordinates() throws {
        var layout = Layout()
        layout.dock("A", at: .right)
        layout.dock("B", at: .left)
        let root = try XCTUnwrap(layout.rootID)
        let a = try XCTUnwrap(layout.node(for: "A"))
        let b = try XCTUnwrap(layout.node(for: "B"))
        layout.dock("C", at: .top, beside: a)
        let c = try XCTUnwrap(layout.node(for: "C"))
        let branch = try XCTUnwrap(layout.parent(of: c))
        XCTAssertEqual(layout.ids, ["B", "A", "C"])
        XCTAssertEqual(layout.children(of: root), [b, branch])
        XCTAssertEqual(layout.children(of: branch), [a, c])
        XCTAssertEqual(layout.parent(of: a), branch)
        let output = layout.render(in: screen)
        XCTAssertEqual(output.frames[root], screen)
        XCTAssertEqual(output.frames[b], CGRect(x: -1200, y: 100, width: 596, height: 800))
        XCTAssertEqual(output.frames[branch], CGRect(x: -596, y: 100, width: 596, height: 800))
        XCTAssertEqual(output.frames[a], CGRect(x: -596, y: 100, width: 596, height: 396))
        XCTAssertEqual(output.frames[c], CGRect(x: -596, y: 504, width: 596, height: 396))
        XCTAssertEqual(output.seams.map(\.vertical), [true, false])
        XCTAssertEqual(output.seams.first?.bounds, screen)
        XCTAssertEqual(output.seams.last?.frame, CGRect(x: -596, y: 496, width: 596, height: 8))

        layout.resize(branch, ratio: 0.25)
        let resized = layout.render(in: screen)
        XCTAssertEqual(resized.frames[b], output.frames[b])
        XCTAssertEqual(resized.frames[a]?.height, 196)
        XCTAssertEqual(resized.frames[c]?.minY, 304)
        XCTAssertEqual(resized.seams.last?.frame.midY, 300)
    }

    func testWholeTreeAndNestedBranchDrops() throws {
        var layout = Layout()
        layout.dock("A", at: .center)
        layout.dock("B", at: .right)
        let branch = try XCTUnwrap(layout.rootID)
        layout.dock("C", at: .bottom)
        layout.dock("D", at: .left, beside: branch)
        XCTAssertEqual(layout.ids, ["C", "D", "A", "B"])
        XCTAssertEqual(layout.windows(in: branch), ["A", "B"])
        let zoomed = layout.render(in: screen, zoom: branch)
        XCTAssertEqual(zoomed.tiles.map(\.active), ["A", "B"])
        XCTAssertEqual(zoomed.seams.count, 1)
        XCTAssertEqual(zoomed.frames[branch], screen)
        XCTAssertEqual(layout.render(in: screen, zoom: UUID()), layout.render(in: screen))
        layout.remove("A")
        XCTAssertFalse(layout.contains(branch))
        XCTAssertEqual(layout.ids, ["C", "D", "B"])
        layout.remove("D")
        layout.remove("C")
        XCTAssertEqual(layout.rootID, layout.node(for: "B"))
    }

    func testTabsSelectTearOffAndRejoin() throws {
        var layout = Layout()
        for name in ["A", "B", "C"] { layout.dock(name, at: .center) }
        let group = try XCTUnwrap(layout.rootID)
        XCTAssertEqual(layout.render(in: screen).tiles.first?.active, "C")
        layout.select("B")
        XCTAssertEqual(layout.render(in: screen).tiles.first?.active, "B")
        layout.dock("B", at: .center, beside: group)
        XCTAssertEqual(layout.windows(in: group), ["A", "B", "C"])
        layout.dock("B", at: .right, beside: group)
        XCTAssertEqual(layout.windows(in: group), ["A", "C"])
        XCTAssertEqual(layout.render(in: screen).tiles.map(\.active), ["C", "B"])
        layout.dock("B", at: .center, beside: group)
        XCTAssertEqual(layout.rootID, group)
        XCTAssertEqual(layout.render(in: screen).tiles.first?.windows, ["A", "C", "B"])
        layout.remove("A")
        XCTAssertEqual(layout.render(in: screen).tiles.first?.active, "B")
        layout.remove("B")
        XCTAssertEqual(layout.render(in: screen).tiles.first?.active, "C")
    }

    func testReorderingTabsPreservesSelectionHiddenTabsAndPersistence() throws {
        var layout = Layout()
        for name in ["A", "B", "C", "D"] { layout.dock(name, at: .center) }
        let group = try XCTUnwrap(layout.rootID)
        layout.select("B")
        layout.moveTab("D", to: "B")
        XCTAssertEqual(layout.windows(in: group), ["A", "D", "B", "C"])
        XCTAssertEqual(layout.render(in: screen).tiles.first?.active, "B")
        layout.moveTab("A", to: "C")
        XCTAssertEqual(layout.windows(in: group), ["D", "B", "C", "A"])
        XCTAssertEqual(layout.render(in: screen).tiles.first?.active, "B")
        // Moving across a hidden window still lands at the expected visible slot.
        layout.moveTab("D", to: "C")
        XCTAssertEqual(layout.windows(in: group), ["B", "C", "D", "A"])
        XCTAssertEqual(layout.render(in: screen, hidden: ["B"]).tiles.first?.windows, ["C", "D", "A"])
        // Ignore no-ops and cross-tile targets.
        layout.dock("E", at: .right)
        let before = layout
        layout.moveTab("A", to: "A")
        layout.moveTab("A", to: "E")
        layout.moveTab("missing", to: "A")
        XCTAssertEqual(layout, before)
        let restored = try JSONDecoder().decode(Layout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(restored.windows(in: group), ["B", "C", "D", "A"])
    }

    func testRedockInsideOwnParentAndMoveAcrossTree() throws {
        var layout = Layout()
        layout.dock("A", at: .left)
        layout.dock("B", at: .right)
        let pair = try XCTUnwrap(layout.rootID)
        let a = try XCTUnwrap(layout.node(for: "A"))
        layout.resize(pair, ratio: 0.35)
        let before = layout
        layout.dock("A", at: .left, beside: layout.node(for: "B"))
        XCTAssertEqual(layout, before)
        layout.dock("C", at: .right)
        let root = try XCTUnwrap(layout.rootID)
        layout.dock("A", at: .top, beside: pair)
        XCTAssertEqual(layout.parent(of: a), pair)
        XCTAssertEqual(layout.rootID, root)
        XCTAssertEqual(layout.ids, ["B", "A", "C"])
        XCTAssertEqual(layout.node(for: "A"), a)
        layout.dock("C", at: .left, beside: a)
        XCTAssertEqual(layout.ids, ["B", "C", "A"])
        layout.dock("A", at: .bottom)
        XCTAssertEqual(layout.ids, ["A", "B", "C"])
        XCTAssertEqual(layout.node(for: "A"), a)
        layout.dock("A", at: .center, beside: layout.node(for: "B"))
        XCTAssertEqual(layout.ids, ["B", "A", "C"])
        XCTAssertEqual(layout.render(in: screen).tiles.map(\.active), ["A", "C"])
    }

    func testMinimizingDoesNotChangeSelectionOrRatios() throws {
        var layout = Layout()
        layout.dock("A", at: .center)
        layout.dock("B", at: .center)
        layout.dock("C", at: .right)
        let c = try XCTUnwrap(layout.node(for: "C"))
        let pair = try XCTUnwrap(layout.rootID)
        layout.resize(pair, ratio: 0.66)
        layout.dock("D", at: .top)
        let full = layout.render(in: screen)
        let minimized = layout.render(in: screen, zoom: c, hidden: ["B", "C"])
        XCTAssertEqual(minimized.tiles.map(\.windows), [["A"]])
        XCTAssertEqual(minimized.tiles.first?.active, "A")
        XCTAssertEqual(minimized.frames[pair], screen)
        XCTAssertNil(minimized.frames[c])
        XCTAssertTrue(minimized.seams.isEmpty)
        XCTAssertEqual(layout.render(in: screen, hidden: ["A", "B", "C"]).tiles.first?.frame, screen)
        XCTAssertEqual(layout.render(in: screen, hidden: Set(layout.ids)), LayoutResult())
        XCTAssertEqual(layout.render(in: screen), full)
        XCTAssertEqual(full.tiles.first?.active, "B")
    }

    func testReconnectingSavedWindowsIsSimultaneousAndDeduplicated() throws {
        var layout = Layout()
        layout.dock("A", at: .center)
        layout.dock("B", at: .center)
        layout.dock("C", at: .right)
        layout.dock("D", at: .top)
        let ab = try XCTUnwrap(layout.node(for: "A"))
        let c = try XCTUnwrap(layout.node(for: "C"))
        layout.remap(["A": "B", "B": "A", "D": "E"])
        XCTAssertEqual(layout.ids, ["B", "A", "C", "E"])
        XCTAssertEqual(layout.node(for: "A"), ab)
        XCTAssertEqual(layout.render(in: screen).tiles.first?.active, "A")
        layout.remap(["B": "A", "C": "E", "A": "C"])
        XCTAssertEqual(layout.ids, ["A", "C", "E"])
        XCTAssertEqual(layout.node(for: "C"), ab)
        XCTAssertFalse(layout.contains(c))
        layout.remap(["A": "X", "C": "X", "E": "X"])
        XCTAssertEqual(layout.ids, ["X"])
        XCTAssertEqual(layout.rootID, ab)
    }

    func testTinyFramesAndExtremeRatios() throws {
        var layout = Layout()
        layout.dock("One", at: .left)
        layout.dock("Two", at: .right)
        let pair = try XCTUnwrap(layout.rootID)
        layout.resize(pair, ratio: 100)
        layout.resize(pair, ratio: .nan)
        XCTAssertEqual(layout.render(in: screen).seams.first?.ratio, 0.95)
        layout.resize(pair, ratio: -1)
        XCTAssertEqual(layout.render(in: screen).seams.first?.ratio, 0.05)
        XCTAssertEqual(layout.render(in: screen, gap: -40).seams.first?.frame.width, 0)
        XCTAssertEqual(layout.render(in: .zero), LayoutResult())
        let tiny = CGRect(x: 0, y: 0, width: 2, height: 2)
        let result = layout.render(in: tiny, gap: 50)
        XCTAssertTrue(result.tiles.allSatisfy { $0.frame.width > 0 && tiny.contains($0.frame) })
        XCTAssertFalse(result.tiles[0].frame.intersects(result.tiles[1].frame))
    }

    func testPersistenceIncludesDeepNestingAndRejectsCycles() throws {
        var layout = Layout()
        for i in 0..<300 { layout.dock(String(i), at: i.isMultiple(of: 2) ? .top : .left) }
        let data = try JSONEncoder().encode(layout)
        let restored = try JSONDecoder().decode(Layout.self, from: data)
        XCTAssertEqual(restored, layout)
        XCTAssertEqual(restored.render(in: screen).tiles.count, 300)
        let root = try XCTUnwrap(layout.rootID)
        let child = try XCTUnwrap(layout.children(of: root).first)
        let corrupt = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: child.uuidString, with: root.uuidString)
        XCTAssertThrowsError(try JSONDecoder().decode(Layout.self, from: Data(corrupt.utf8)))
    }

    func testRepeatedMovesPreserveAllWindowsAndCoverTheScreen() throws {
        var layout = Layout()
        let names = (0..<16).map { "Window \($0)" }
        for name in names { layout.dock(name, at: .center) }
        for index in 0..<150 {
            let name = names[index % names.count]
            let anchor = names[(index * 7 + 1) % names.count]
            let edge = DockEdge.allCases[index % DockEdge.allCases.count]
            let destination = index.isMultiple(of: 3) ? layout.rootID : layout.node(for: anchor)
            layout.dock(name, at: edge, beside: destination)
            let output = layout.render(in: screen)
            let windows = output.tiles.flatMap(\.windows)
            XCTAssertEqual(windows.sorted(), names.sorted())
            XCTAssertEqual(output.seams.count, output.tiles.count - 1)
            let rectangles = output.tiles.map(\.frame) + output.seams.map(\.frame)
            let area = rectangles.reduce(CGFloat.zero) { $0 + $1.width * $1.height }
            XCTAssertEqual(area, screen.width * screen.height, accuracy: 0.01)
            let data = try JSONEncoder().encode(layout)
            XCTAssertEqual(try JSONDecoder().decode(Layout.self, from: data), layout)
        }
    }
}
