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

    func testReturningWindowMovesBeforeItsSizeIsLimitedByTheScreenEdge() {
        let waiting = CGRect(x: 1919, y: 1079, width: 900, height: 600)
        let home = CGRect(x: 100, y: 60, width: 1200, height: 940)
        XCTAssertEqual(FrameWrite.steps(from: waiting, to: home), [.move(home.origin), .resize(home.size)])
        XCTAssertEqual(FrameWrite.steps(from: nil, to: home), [.move(home.origin), .resize(home.size)])
        XCTAssertEqual(FrameWrite.steps(from: rect(2), to: rect(3)), [.move(rect(3).origin)])
        XCTAssertEqual(FrameWrite.steps(from: waiting, to: CGRect(origin: waiting.origin, size: home.size)),
                       [.resize(home.size)])
        XCTAssertEqual(FrameWrite.steps(from: home, to: home), [])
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

    func testWindowStillOnItsWayOutGoesStraightToTheLastDestination() {
        let app = SlowApp()
        let writer = LiveFrameWriter(initial: rect(0)) { _, target in app.accept(target) }
        writer.submit(rect(1))
        XCTAssertEqual(app.started.wait(timeout: .now() + 2), .success)
        writer.submit(rect(2))
        writer.submit(rect(3))
        app.resume.signal()
        writer.waitForCompletion()
        XCTAssertEqual(app.received, [rect(1), rect(3)])
    }

    func testUnansweredWriteIsTriedAgain() {
        let app = SlowApp()
        app.resume.signal()
        let writer = LiveFrameWriter(initial: rect(0)) { previous, target in
            _ = app.accept(target)
            return previous == nil
        }
        for _ in 0..<3 {
            writer.submit(rect(1))
            writer.waitForCompletion()
        }
        XCTAssertEqual(app.received, [rect(1), rect(1)])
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
