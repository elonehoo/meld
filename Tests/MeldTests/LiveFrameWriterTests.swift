import AppKit
@testable import Meld
import XCTest

final class LiveFrameWriterTests: XCTestCase {
    // Hold a simulated slow app inside its first write while more pointer
    // input arrives. No sleeps are needed to establish the ordering.
    private final class SlowApp: @unchecked Sendable {
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let lock = NSLock()
        private var history: [CGRect] = []
        var received: [CGRect] { lock.withLock { history } }

        func accept(_ target: CGRect) -> Bool {
            let first = lock.withLock {
                history.append(target)
                return history.count == 1
            }
            if first {
                started.signal()
                return resume.wait(timeout: .now() + 2) == .success
            }
            return true
        }
    }

    private func rect(_ x: Int) -> CGRect {
        CGRect(x: x, y: 100, width: 540, height: 380)
    }

    func testLiveWriteOrderKeepsIntermediateFramesOnScreen() {
        let small = CGRect(x: 250, y: 770, width: 480, height: 220)
        let large = CGRect(x: 100, y: 100, width: 900, height: 890)
        XCTAssertEqual(FrameWrite.steps(from: small, to: large), [.move(large.origin), .resize(large.size)])
        XCTAssertEqual(FrameWrite.steps(from: large, to: small), [.resize(small.size), .move(small.origin)])
        let narrow = CGRect(x: 600, y: 125, width: 360, height: 865)
        XCTAssertEqual(FrameWrite.steps(from: small, to: narrow),
                       [.resize(CGSize(width: 360, height: 220)), .move(narrow.origin), .resize(narrow.size)])
        XCTAssertEqual(FrameWrite.steps(from: small, to: small), [])
        XCTAssertEqual(FrameWrite.steps(from: rect(2), to: rect(3)), [.move(rect(3).origin)])
        XCTAssertEqual(FrameWrite.steps(from: small, to: CGRect(origin: small.origin, size: large.size)),
                       [.resize(large.size)])
    }

    func testSlowAppSkipsOutdatedPositions() {
        let app = SlowApp()
        let writer = LiveFrameWriter(initial: rect(0)) { _, target in app.accept(target) }
        writer.submit(rect(1))
        XCTAssertEqual(app.started.wait(timeout: .now() + 2), .success)
        for x in 2...500 { writer.submit(rect(x)) }
        app.resume.signal()
        writer.waitForCompletion()
        XCTAssertEqual(app.received, [rect(1), rect(500)])
        writer.submit(rect(500))
        writer.waitForCompletion()
        XCTAssertEqual(app.received.count, 2)
    }

    func testReleaseCancelsPendingPositionsAndRejectsLaterInput() {
        let app = SlowApp()
        let writer = LiveFrameWriter(initial: rect(0)) { _, target in app.accept(target) }
        writer.submit(rect(1))
        XCTAssertEqual(app.started.wait(timeout: .now() + 2), .success)
        writer.submit(rect(2))
        writer.cancel()
        writer.submit(rect(3))
        app.resume.signal()
        writer.waitForCompletion()
        XCTAssertEqual(app.received, [rect(1)])
    }

    func testDifferentWindowsUpdateIndependently() {
        let app = SlowApp()
        let writer = LiveFrameWriter(initial: rect(0)) { _, target in app.accept(target) }
        writer.submit(rect(1))
        XCTAssertEqual(app.started.wait(timeout: .now() + 2), .success)
        let other = DispatchSemaphore(value: 0)
        let fast = LiveFrameWriter(initial: rect(0)) { _, _ in other.signal(); return true }
        fast.submit(rect(1))
        XCTAssertEqual(other.wait(timeout: .now() + 1), .success)
        app.resume.signal()
        writer.waitForCompletion()
        fast.waitForCompletion()
    }
}
