import Foundation
import CoreGraphics

/// AX uses the top-left corner. macOS limits a new size to the space below the
/// window's current position, so a window coming back from the edge of the
/// display has to move before it is resized.
enum FrameWrite: Equatable {
    case move(CGPoint)
    case resize(CGSize)

    static func steps(from old: CGRect?, to target: CGRect) -> [FrameWrite] {
        var steps = [FrameWrite]()
        if old?.origin != target.origin { steps.append(.move(target.origin)) }
        if old?.size != target.size { steps.append(.resize(target.size)) }
        return steps
    }
}

/// One writer per native window for the duration of a drag. A slow application
/// can have at most one write in progress and one replaceable destination, so
/// a window that is still leaving when the pointer is released goes straight
/// to its final place. Only the worker reads or changes the last written bounds.
final class LiveFrameWriter: @unchecked Sendable {
    typealias Write = @Sendable (_ previous: CGRect?, _ destination: CGRect) -> Bool
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending: CGRect?
    private var scheduled = false
    private var previous: CGRect?
    private let write: Write

    init(initial: CGRect?, on queue: DispatchQueue = makeQueue(), write: @escaping Write) {
        previous = initial
        self.queue = queue
        self.write = write
    }

    static func makeQueue() -> DispatchQueue {
        DispatchQueue(label: "com.elonehoo.Meld.frame", qos: .userInteractive)
    }

    func submit(_ destination: CGRect) {
        lock.withLock {
            pending = destination
            if scheduled { return }
            scheduled = true
            queue.async { [self] in drain() }
        }
    }

    private func drain() {
        while let target = takeLatest() {
            guard target != previous else { continue }
            previous = autoreleasepool { write(previous, target) } ? target : nil
        }
    }

    private func takeLatest() -> CGRect? {
        lock.withLock {
            guard let next = pending else { scheduled = false; return nil }
            pending = nil
            return next
        }
    }

    func waitForCompletion() { queue.sync {} }
}
