import AppKit
@testable import Meld
import MeldCore
import XCTest

final class GroupTests: XCTestCase {
    let area = CGRect(x: -1500, y: 80, width: 1500, height: 960)
    let frame = CGRect(x: -1340, y: 170, width: 960, height: 680)

    func testPositionRestoresOnAnotherDisplayAndAfterZoom() throws {
        var state = GroupState()
        let id = try XCTUnwrap(state.merge(["a", "b"], frame: frame, in: area))
        XCTAssertEqual(state.project(in: area, visible: ["a", "b"]).first?.frame, frame)
        state.editGroup(id) { $0.zoomed = true }
        XCTAssertEqual(state.project(in: area, visible: ["a", "b"]).first?.frame, area)
        state.editGroup(id) { $0.zoomed = false }
        let duplicate = try JSONDecoder().decode(GroupState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(duplicate.project(in: area, visible: ["a", "b"]).first?.frame, frame)
        let small = CGRect(x: 50, y: 5, width: 750, height: 480)
        XCTAssertEqual(duplicate.project(in: small, visible: ["a", "b"]).first?.frame,
                       CGRect(x: 130, y: 50, width: 480, height: 340))
    }

    func testSwitchingTabsKeepsOuterAndInnerFramesConstant() throws {
        var state = GroupState()
        _ = try XCTUnwrap(state.merge(["a", "b", "c"], frame: frame, in: area))
        func plan() -> Plan { Plan(state: state, bounds: area, visible: Set(state.ids), inset: 0) }
        let a = plan()
        state.select("b")
        let b = plan()
        XCTAssertEqual(a.groups, b.groups)
        XCTAssertEqual(a.targets, b.targets)
        XCTAssertEqual(b.active, ["b"])
        XCTAssertEqual(a.targets["a"], GroupFrame.content(in: frame))
        XCTAssertEqual(a.targets["a"], b.targets["b"])
        XCTAssertEqual(GroupFrame.enclosing(try XCTUnwrap(a.targets["a"])), frame)
    }

    func testMinimizedCompanionLeavesContainerInPlace() throws {
        var state = GroupState()
        let id = try XCTUnwrap(state.merge(["a", "b"], frame: frame, in: area))
        state.editGroup(id) {
            $0.pair = ["a", "b"]
            $0.split = 0.43
        }
        let partial = Plan(state: state, bounds: area, visible: ["b"], inset: 0)
        XCTAssertEqual(partial.active, ["b"])
        XCTAssertEqual(partial.groups[id]?.outer, frame)
        XCTAssertNil(partial.groups[id]?.divider)
        XCTAssertEqual(partial.targets["b"], GroupFrame.content(in: frame))
        let full = Plan(state: state, bounds: area, visible: ["a", "b"], inset: 0)
        XCTAssertEqual(full.groups[id]?.outer, frame)
        XCTAssertNotNil(full.groups[id]?.divider)
        XCTAssertEqual(Set(full.active), ["a", "b"])
    }

    func testPairResizesTogetherAndSurvivesReconnect() throws {
        var state = GroupState()
        let id = try XCTUnwrap(state.merge(["a", "b", "c"], frame: frame, in: area))
        state.editGroup(id) { group in
            group.pair = ["a", "b"]
            group.split = 0.35
        }
        func plan(excluding: Set<String> = []) -> Plan {
            Plan(state: state, bounds: area, visible: Set(state.ids).subtracting(excluding), inset: 0)
        }
        let group = try XCTUnwrap(plan().groups[id])
        let left = try XCTUnwrap(group.panes["a"]), right = try XCTUnwrap(group.panes["b"])
        XCTAssertEqual(left.width / (left.width + right.width), 0.35, accuracy: 0.001)
        XCTAssertEqual(right.minX - left.maxX, GroupFrame.gutter)
        XCTAssertEqual(left.union(right), group.content)
        state.select("c")
        XCTAssertEqual(Set(plan().active), ["a", "c"])
        XCTAssertEqual(plan().targets["c"], right)
        state.reconnect(["a": "new", "c": "newer"])
        XCTAssertEqual(Set(plan().active), ["new", "newer"])
        XCTAssertEqual(Set(plan(excluding: ["new"]).active), ["b", "newer"])
        state.remove("new")
        XCTAssertNil(state.group(id: id)?.split)
        state.remove("newer")
        XCTAssertTrue(state.groups.isEmpty)
    }

    func testAppsAreAsWideAsTheContainerAndEndWithIt() throws {
        var state = GroupState()
        let id = try XCTUnwrap(state.merge(["a", "b"], frame: frame, in: area))
        for split in [false, true] {
            state.editGroup(id) {
                $0.place(frame, in: area)
                if split { $0.pair = ["a", "b"]; $0.split = 0.4 }
            }
            let group = try XCTUnwrap(Plan(state: state, bounds: area, visible: ["a", "b"], inset: 0).groups[id])
            let apps = group.panes.values.reduce(CGRect.null) { $0.union($1) }
            XCTAssertEqual(apps.union(group.strip), group.outer)
            XCTAssertEqual(apps.width, group.outer.width)
            XCTAssertEqual(apps.minY, group.outer.minY)
            XCTAssertEqual(apps.maxY, group.strip.minY)
        }
    }

    func testGripsCoverTheEdgesAndTheDividerAndLittleOfTheApps() throws {
        for split in [false, true] {
            var state = GroupState()
            let id = try XCTUnwrap(state.merge(["a", "b"], frame: frame, in: area))
            state.editGroup(id) {
                if split { $0.pair = ["a", "b"]; $0.split = 0.4 }
            }
            let group = try XCTUnwrap(Plan(state: state, bounds: area, visible: ["a", "b"], inset: 0).groups[id])
            XCTAssertEqual(group.divider != nil, split)
            let whole = group.outer.insetBy(dx: -GroupFrame.reach, dy: -GroupFrame.reach)
            let free = group.outer.insetBy(dx: GroupFrame.hold, dy: GroupFrame.hold)
            var missed = [CGPoint](), blocked = [CGPoint](), unmarked = [CGPoint]()
            for x in stride(from: whole.minX + 0.5, to: whole.maxX, by: 3) {
                for y in stride(from: whole.minY + 0.5, to: whole.maxY, by: 3) {
                    let point = CGPoint(x: x, y: y)
                    let covered = group.grips.contains { $0.contains(point) }
                    let divider = group.divider?.contains(point) == true
                    let corner = min(x - group.outer.minX, group.outer.maxX - x) < GroupFrame.corner &&
                        min(y - group.outer.minY, group.outer.maxY - y) < GroupFrame.corner
                    if divider || !free.contains(point) {
                        if !covered { missed.append(point) }
                    } else if covered && !corner {
                        blocked.append(point)
                    }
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

    @MainActor func testHeaderAndDragPreviewCoverTheFullStripBeforeAndAfterOverlapChecks() throws {
        let header = GroupHeader(frame: CGRect(x: 0, y: 0, width: 700, height: GroupFrame.header))
        let preview = StillHeader(copying: header)
        let layer = try XCTUnwrap(header.layer)
        let cover = try XCTUnwrap(preview.layer?.sublayers?.first)
        XCTAssertTrue(layer.masksToBounds)
        for part in [layer, cover] {
            XCTAssertEqual(part.maskedCorners, [.layerMinXMaxYCorner, .layerMaxXMaxYCorner])
            XCTAssertEqual(part.cornerRadius, GroupFrame.radius)
            XCTAssertEqual(part.cornerCurve, .continuous)
        }
        for height in [GroupFrame.header, 22] {
            let size = CGSize(width: 700, height: height)
            header.setFrameSize(size)
            preview.setFrameSize(size)
            preview.layoutSubtreeIfNeeded()
            XCTAssertEqual(cover.frame, preview.bounds)
            XCTAssertEqual(cover.backgroundColor, StripTone.color(for: header.effectiveAppearance))
            for covered in [false, true] {
                header.needsBackdrop = covered
                let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 700, pixelsHigh: Int(height),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0))
                let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                header.draw(header.bounds)
                NSGraphicsContext.restoreGraphicsState()
                let bottom = try XCTUnwrap(bitmap.colorAt(x: 350, y: 1))
                XCTAssertEqual(bottom.alphaComponent, 1)
                XCTAssertEqual(bitmap.colorAt(x: 350, y: Int(height) - 2), bottom)
            }
        }
    }

    @MainActor func testGroupHeaderDragsTabsToReorderAndTearOff() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 38),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let header = GroupHeader(frame: CGRect(x: 0, y: 0, width: 700, height: 38))
        window.contentView = header
        let items = ["a", "b", "c", "d"].enumerated().map { index, id in
            ManagedWindow(id: id, pid: pid_t(100 + index), bundleID: "com.example.\(id)",
                          appName: id.uppercased(), title: id.uppercased(),
                          frame: CGRect(x: 0, y: 0, width: 600, height: 400),
                          minimized: false, onScreen: true)
        }
        header.update(items: items, active: "b", pair: nil, enlarged: false)
        header.layoutSubtreeIfNeeded()
        XCTAssertEqual(header.displayedTabOrder, ["a", "b", "c", "d"])

        var reordered = [(String, String)]()
        var detached = [String]()
        var selected = [String]()
        header.reorder = { reordered.append(($0, $1)) }
        header.detach = { detached.append($0) }
        header.select = { selected.append($0) }

        let slotWidth = floor((700.0 - 4 * 27 - 8 - 26 - 16) / 4)
        func center(slot: Int) -> CGPoint { CGPoint(x: 26 + (CGFloat(slot) + 0.5) * slotWidth, y: 19) }
        func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                             timestamp: 0, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }

        header.mouseDown(with: try event(.leftMouseDown, at: center(slot: 0)))
        header.mouseDragged(with: try event(.leftMouseDragged, at: center(slot: 2)))
        XCTAssertEqual(header.displayedTabOrder, ["b", "c", "a", "d"])
        header.mouseUp(with: try event(.leftMouseUp, at: center(slot: 2)))
        XCTAssertEqual(reordered.map { "\($0.0)->\($0.1)" }, ["a->c"])
        XCTAssertTrue(detached.isEmpty && selected.isEmpty)

        header.mouseDown(with: try event(.leftMouseDown, at: center(slot: 3)))
        header.mouseDragged(with: try event(.leftMouseDragged, at: center(slot: 0)))
        XCTAssertEqual(header.displayedTabOrder, ["d", "a", "b", "c"])
        header.mouseUp(with: try event(.leftMouseUp, at: center(slot: 0)))
        XCTAssertEqual(reordered.map { "\($0.0)->\($0.1)" }, ["a->c", "d->a"])

        let outside = CGPoint(x: center(slot: 1).x, y: -25)
        header.mouseDown(with: try event(.leftMouseDown, at: center(slot: 1)))
        header.mouseDragged(with: try event(.leftMouseDragged, at: outside))
        XCTAssertEqual(header.displayedTabOrder, ["a", "b", "c", "d"])
        header.mouseUp(with: try event(.leftMouseUp, at: outside))
        XCTAssertEqual(detached, ["b"])

        header.mouseDown(with: try event(.leftMouseDown, at: center(slot: 3)))
        header.mouseDragged(with: try event(.leftMouseDragged, at: outside))
        header.mouseDragged(with: try event(.leftMouseDragged, at: center(slot: 1)))
        XCTAssertEqual(header.displayedTabOrder, ["a", "d", "b", "c"])
        header.mouseUp(with: try event(.leftMouseUp, at: center(slot: 1)))
        XCTAssertEqual(reordered.map { "\($0.0)->\($0.1)" }, ["a->c", "d->a", "d->b"])
        XCTAssertEqual(detached, ["b"])

        header.mouseDown(with: try event(.leftMouseDown, at: center(slot: 0)))
        header.mouseDragged(with: try event(.leftMouseDragged, at: center(slot: 2)))
        header.mouseDragged(with: try event(.leftMouseDragged, at: center(slot: 0)))
        header.mouseUp(with: try event(.leftMouseUp, at: center(slot: 0)))
        XCTAssertEqual(reordered.count, 3)
        XCTAssertTrue(selected.isEmpty)

        header.mouseDown(with: try event(.leftMouseDown, at: center(slot: 2)))
        header.mouseUp(with: try event(.leftMouseUp, at: center(slot: 2)))
        XCTAssertEqual(selected, ["c"])

        // Both edges of the taller tab select it instead of moving the group.
        for y in [CGFloat(4), header.bounds.height - 4] {
            let edge = CGPoint(x: center(slot: 0).x, y: y)
            header.mouseDown(with: try event(.leftMouseDown, at: edge))
            header.mouseUp(with: try event(.leftMouseUp, at: edge))
        }
        XCTAssertEqual(selected, ["c", "a", "a"])
    }

    @MainActor func testReorderingTabsUpdatesStoreAndSplitPairOrder() throws {
        let suite = "com.elonehoo.Meld.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MeldStore(defaults: defaults)
        store.desktop.state.clear()
        let id = try XCTUnwrap(store.desktop.state.merge(["a", "b", "c"]))
        store.desktop.state.editGroup(id) { group in
            group.pair = ["a", "b"]
            group.split = 0.5
        }
        store.reorderTab("c", to: "b")
        XCTAssertEqual(store.state.group(id: id)?.windows, ["a", "c", "b"])
        XCTAssertEqual(store.state.group(id: id)?.pair, ["a", "b"])
        store.reorderTab("b", to: "a")
        XCTAssertEqual(store.state.group(id: id)?.windows, ["b", "a", "c"])
        XCTAssertEqual(store.state.group(id: id)?.pair, ["b", "a"])
    }
}
