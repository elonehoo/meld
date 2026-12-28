import AppKit
import XCTest
@testable import Meld

final class AccessTests: XCTestCase {
    func testWindowFirstSeenOffscreenGetsTheSameIDAsAfterRestart() {
        let temporary = ManagedWindow.identifier(pid: 321, number: nil, previous: nil)
        XCTAssertEqual(ManagedWindow.identifier(pid: 321, number: nil, previous: temporary), temporary)
        let shown = ManagedWindow.identifier(pid: 321, number: 72, previous: temporary)
        XCTAssertEqual(shown, "321:72")
        XCTAssertEqual(shown, ManagedWindow.identifier(pid: 321, number: 72, previous: nil))
    }

    @MainActor func testSlowObserverRegistrationDoesNotBlockOrRepeatWhilePending() async {
        let started = expectation(description: "Registration started")
        let finished = expectation(description: "Registration finished")
        let release = DispatchSemaphore(value: 0)
        let observer = AppWindowObserver(register: { pid, _ in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertEqual(pid, 321)
            started.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 2), .success)
            finished.fulfill()
            return nil
        }, onChange: { XCTFail("No observers registered") })

        observer.watch(pids: [321, 0])
        await fulfillment(of: [started], timeout: 1)
        observer.watch(pids: [321])
        observer.stop()
        release.signal()
        await fulfillment(of: [finished], timeout: 1)
    }

    func testTabScanTimeoutKeepsCompleteTitlesButClosingTabsClearsThem() {
        let previous = ["First", "Second"]
        var budget = TabScanBudget()
        XCTAssertEqual(budget.read(previous: previous) { _ in nil }, previous)
        XCTAssertEqual(budget.read(previous: previous) { _ in [] }, [])
        XCTAssertEqual(budget.read(previous: previous) { _ in ["New", "Second"] }, ["New", "Second"])
    }

    func testExhaustedTabScanBudgetSkipsLaterQueries() {
        var budget = TabScanBudget(remaining: .zero)
        let previous = ["First", "Second"]
        let result = budget.read(previous: previous) { _ in
            XCTFail("An exhausted scan should not wait for another app")
            return []
        }
        XCTAssertEqual(result, previous)
    }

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

    func testOnlyReturningSingleWindowMayChangeItsNumberAtTheSameFrame() {
        var order = WindowOrder([row(101)])
        XCTAssertNil(order.take(pid: 321, bounds: bounds, number: 100))
        XCTAssertNil(order.take(pid: 321, bounds: bounds.offsetBy(dx: 90, dy: 80), number: 100,
                                returningSingleWindow: true))
        XCTAssertEqual(order.take(pid: 321, bounds: bounds, number: 100, returningSingleWindow: true)?.number, 101)
        XCTAssertFalse(order.hasWindows(for: 321))
        var ambiguous = WindowOrder([row(101), row(102)])
        XCTAssertNil(ambiguous.take(pid: 321, bounds: bounds, number: 100, returningSingleWindow: true))
        XCTAssertEqual(ambiguous.take(pid: 321, bounds: bounds, number: 102, returningSingleWindow: true)?.number, 102)
    }
}
