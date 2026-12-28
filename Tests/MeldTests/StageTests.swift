import AppKit
@testable import Meld
import MeldCore
import XCTest

final class StageTests: XCTestCase {
    private func display(_ id: String, _ frame: CGRect) -> Display {
        Display(id: id, name: id, frame: frame, usable: frame.insetBy(dx: 0, dy: 12))
    }

    /// A window as macOS shows it after raising its title bar onto a display.
    private func seen(_ spot: CGRect, on display: Display) -> CGRect {
        display.frame.intersection(spot.offsetBy(dx: 0, dy: 40))
    }

    func testWaitingWindowLeavesASliverOnItsDisplayAndNothingOnTheNeighbours() {
        let window = CGRect(x: 300, y: 200, width: 900, height: 600)
        let home = display("home", CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let left = display("left", CGRect(x: -1440, y: 0, width: 1440, height: 900))
        let right = display("right", CGRect(x: 1920, y: 0, width: 2560, height: 1440))
        let below = display("below", CGRect(x: 0, y: -1080, width: 1920, height: 1080))
        for (displays, corner) in [([home], home.frame.maxX), ([home, left], home.frame.maxX),
                                   ([home, right], home.frame.minX), ([left, home, right], left.frame.minX),
                                   ([home, below], below.frame.maxX)] {
            let spot = displays.parking(for: window, from: home)
            XCTAssertEqual(spot.size, window.size)
            XCTAssertTrue(abs(spot.minX - corner) == 1 || abs(spot.maxX - corner) == 1, "\(displays.map(\.id)): \(spot)")
            let visible = displays.map { seen(spot, on: $0) }.filter { !$0.isEmpty }
            XCTAssertEqual(visible.map(\.width), [1])
        }
    }

    func testOnlyGroupsThatMoveGetAStandIn() throws {
        let area = CGRect(x: 0, y: 0, width: 1600, height: 900)
        var state = GroupState()
        let first = try XCTUnwrap(state.merge(["a", "b"], frame: CGRect(x: 40, y: 40, width: 700, height: 500), in: area))
        let second = try XCTUnwrap(state.merge(["c", "d"], frame: CGRect(x: 800, y: 40, width: 700, height: 500), in: area))
        func plan() -> Plan { Plan(state: state, bounds: area, visible: ["a", "b", "c", "d"], inset: 0) }
        let base = plan()
        XCTAssertEqual(plan().changed(since: base), [])
        state.editGroup(first) { $0.pair = ["a", "b"]; $0.split = 0.4 }
        XCTAssertEqual(plan().changed(since: base), [first])
        state.editGroup(first) { $0.split = nil; $0.place(CGRect(x: 80, y: 60, width: 500, height: 400), in: area) }
        XCTAssertEqual(plan().changed(since: base), [first])
        state.editGroup(first) { $0.place(CGRect(x: 40, y: 40, width: 700, height: 500), in: area) }
        XCTAssertEqual(plan(), base)
        state.editGroup(second) { $0.place(CGRect(x: 820, y: 40, width: 700, height: 500), in: area) }
        XCTAssertEqual(plan().changed(since: base), [second])
    }

    private func image(_ size: CGSize, corner: CGFloat, alpha: CGFloat = 1) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.9, green: 0.4, blue: 0.1, alpha: alpha))
        context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.fillPath()
        return try XCTUnwrap(context.makeImage())
    }

    func testPictureFollowsTheCornersOfItsWindow() throws {
        let round = try XCTUnwrap(WindowPicture(try image(CGSize(width: 1200, height: 800), corner: 32), scale: 2))
        XCTAssertEqual(round.radius, 16, accuracy: 1)
        let soft = NSBitmapImageRep(cgImage: round.soft)
        for (x, y) in [(0, 0), (soft.pixelsWide - 1, 0), (0, soft.pixelsHigh - 1), (soft.pixelsWide / 2, soft.pixelsHigh / 2)] {
            let color = try XCTUnwrap(soft.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            XCTAssertEqual(color.alphaComponent, 1, accuracy: 0.02)
            XCTAssertEqual(color.redComponent, 0.9, accuracy: 0.05)
        }
        XCTAssertEqual(try XCTUnwrap(WindowPicture(try image(CGSize(width: 500, height: 900), corner: 0), scale: 1)).radius, 0)
        XCTAssertNotNil(WindowPicture(try image(CGSize(width: 2, height: 2), corner: 0), scale: 1))
        let glass = try XCTUnwrap(WindowPicture(try image(CGSize(width: 700, height: 500), corner: 17, alpha: 0.6), scale: 1))
        XCTAssertEqual(glass.radius, 17, accuracy: 1)
    }

    @MainActor func testPictureIsOnlyReplacedWhileTheSizeDiffers() throws {
        let pane = StagePane(icon: nil, focused: true)
        func resize(_ width: CGFloat) {
            pane.setFrameSize(CGSize(width: width, height: 400))
            pane.layoutSubtreeIfNeeded()
        }
        resize(600)
        XCTAssertTrue(pane.suggested, "There is no picture yet")
        pane.picture = WindowPicture(try image(CGSize(width: 600, height: 400), corner: 10), scale: 1)
        pane.layoutSubtreeIfNeeded()
        XCTAssertFalse(pane.suggested)
        pane.setFrameOrigin(CGPoint(x: 90, y: 40))
        pane.layoutSubtreeIfNeeded()
        XCTAssertFalse(pane.suggested)
        resize(480)
        XCTAssertTrue(pane.suggested)
        resize(600)
        XCTAssertFalse(pane.suggested)
    }

    func testPreferencesFromAnEarlierVersionKeepTheirValues() throws {
        let legacy = #"{"docking":false,"requireOption":true,"gap":18,"keys":true,"restore":false}"#
        let options = try JSONDecoder().decode(Options.self, from: Data(legacy.utf8))
        XCTAssertFalse(options.dragMerge)
        XCTAssertTrue(options.requireOption)
        XCTAssertFalse(options.restore)
        XCTAssertFalse(options.singleWindowInMissionControl)
        XCTAssertNil(options.pictures)
    }

    func testMissionControlPreferenceDefaultsOffAndPersistsChanges() throws {
        var options = Options()
        XCTAssertFalse(options.singleWindowInMissionControl)
        for enabled in [true, false] {
            options.singleWindowInMissionControl = enabled
            let data = try JSONEncoder().encode(options)
            XCTAssertEqual(try JSONDecoder().decode(Options.self, from: data), options)
        }
    }
}
