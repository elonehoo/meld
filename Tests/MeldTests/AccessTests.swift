import AppKit
import XCTest
@testable import Meld

final class AccessTests: XCTestCase {
    func testOnlyPreviouslyVerifiedStandardWindowsMayTemporarilyReportDialog() {
        XCTAssertTrue(ManagedWindow.accepts(subrole: "AXStandardWindow", known: false, temporarilyHidden: false))
        XCTAssertFalse(ManagedWindow.accepts(subrole: "AXDialog", known: false, temporarilyHidden: true))
        XCTAssertFalse(ManagedWindow.accepts(subrole: "AXDialog", known: true, temporarilyHidden: false))
        XCTAssertTrue(ManagedWindow.accepts(subrole: "AXDialog", known: true, temporarilyHidden: true))
        XCTAssertFalse(ManagedWindow.accepts(subrole: "AXFloatingWindow", known: true, temporarilyHidden: true))
    }

    func testTopLeftAndBottomLeftCoordinatesRoundTripAcrossDisplays() {
        let above = CGRect(x: -200, y: 1130, width: 900, height: 600)
        let below = CGRect(x: 1920, y: -600, width: 950, height: 600)
        XCTAssertEqual(WindowGeometry.flip(above, primaryHeight: 1080).origin, CGPoint(x: -200, y: -650))
        XCTAssertEqual(WindowGeometry.flip(below, primaryHeight: 1080).origin, CGPoint(x: 1920, y: 1080))
        for frame in [above, below, CGRect(x: 0, y: 0, width: 1920, height: 1080)] {
            let converted = WindowGeometry.flip(frame, primaryHeight: 1080)
            XCTAssertEqual(WindowGeometry.flip(converted, primaryHeight: 1080), frame)
        }
    }

    func testInvalidAXFramesAreIgnored() {
        XCTAssertFalse(WindowGeometry.valid(.zero))
        XCTAssertFalse(WindowGeometry.valid(.null))
        XCTAssertFalse(WindowGeometry.valid(.infinite))
        XCTAssertFalse(WindowGeometry.valid(CGRect(x: 0, y: 0, width: -1, height: 400)))
        XCTAssertFalse(WindowGeometry.valid(CGRect(x: CGFloat.nan, y: 10, width: 640, height: 400)))
        XCTAssertFalse(WindowGeometry.valid(CGRect(x: 100, y: 10, width: CGFloat.infinity, height: 400)))
    }

    func testTitleBandExcludesButtonsResizeEdgesAndEmptyContent() {
        let window = CGRect(x: -810, y: -560, width: 800, height: 500)
        let close = CGRect(x: -802, y: -552, width: 16, height: 16)
        let zoom = close.offsetBy(dx: 46, dy: 0)
        func accepts(_ dx: CGFloat, _ dy: CGFloat) -> Bool {
            WindowGeometry.inTitleBand(CGPoint(x: window.minX + dx, y: window.minY + dy),
                                       window: window, close: close, zoom: zoom)
        }
        XCTAssertTrue(accepts(240, 16))
        for x in [16, 39, 62, 74, 795] { XCTAssertFalse(accepts(CGFloat(x), 16)) }
        for y in [-4, 1, 31, 90] { XCTAssertFalse(accepts(240, CGFloat(y))) }
    }

    func testTitleBandRequiresAlignedStandardWindowControls() {
        let close = CGRect(x: bounds.minX + 18, y: bounds.minY + 18, width: 16, height: 16)
        let zoom = close.offsetBy(dx: 46, dy: 0)
        let point = CGPoint(x: bounds.midX, y: close.midY)
        XCTAssertTrue(WindowGeometry.inTitleBand(point, window: bounds, close: close, zoom: zoom))
        XCTAssertFalse(WindowGeometry.inTitleBand(point, window: bounds, close: zoom, zoom: close))
        XCTAssertFalse(WindowGeometry.inTitleBand(point, window: bounds, close: close, zoom: zoom.offsetBy(dx: 0, dy: 10)))
        XCTAssertFalse(WindowGeometry.inTitleBand(point, window: bounds, close: .zero, zoom: zoom))
    }

    private let bounds = CGRect(x: 120, y: 44, width: 900, height: 580)

    private func row(_ number: CGWindowID, pid: pid_t = 321, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
        [
            kCGWindowNumber as String: NSNumber(value: number),
            kCGWindowOwnerPID as String: NSNumber(value: pid),
            kCGWindowLayer as String: NSNumber(value: layer),
            kCGWindowAlpha as String: NSNumber(value: alpha),
            kCGWindowBounds as String: bounds.dictionaryRepresentation,
        ]
    }

    func testSameFrameTabsClaimTheirOwnWindowNumbersAndZOrderOnlyOnce() {
        var order = WindowOrder([row(16), row(27), row(38, pid: 123)])
        let back = order.take(pid: 321, bounds: bounds, number: 27)
        XCTAssertEqual(back?.rank, 1)
        XCTAssertEqual(back?.number, 27)
        XCTAssertNil(order.take(pid: 321, bounds: bounds, number: 27))
        XCTAssertEqual(order.take(pid: 321, bounds: bounds, number: nil)?.number, 16)
        XCTAssertNil(order.take(pid: 321, bounds: bounds, number: nil))
        XCTAssertEqual(order.take(pid: 123, bounds: bounds, number: nil)?.rank, 2)
    }

    func testClaimIgnoresPanelsAndTransparentWindowsAndToleratesRounding() {
        var order = WindowOrder([row(31, layer: 3), row(32, alpha: 0), row(33)])
        XCTAssertNil(order.take(pid: 321, bounds: bounds.offsetBy(dx: 100, dy: 200), number: nil))
        let match = order.take(pid: 321, bounds: bounds.offsetBy(dx: 0.5, dy: -0.5), number: nil)
        XCTAssertEqual(match?.number, 33)
        XCTAssertFalse(order.hasWindows(for: 321))
    }

    func testKnownIDSurvivesAMoveBetweenQuartzAndAXQueries() {
        var order = WindowOrder([row(100)])
        let moved = bounds.offsetBy(dx: 90, dy: 80)
        XCTAssertEqual(order.take(pid: 321, bounds: moved, number: 100)?.rank, 0)
    }
}
