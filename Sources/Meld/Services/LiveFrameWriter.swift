import Foundation
import CoreGraphics

/// AX uses the top-left corner. Shrink before moving towards a screen edge,
/// and move away from an edge before growing. Otherwise macOS may accept the
/// request but clamp the new size to the space at the *old* position.
enum FrameWrite: Equatable {
    case move(CGPoint)
    case resize(CGSize)

    static func steps(from old: CGRect?, to target: CGRect) -> [FrameWrite] {
        guard let old else { return [.move(target.origin), .resize(target.size), .move(target.origin)] }
        if old == target { return [] }
        if old.size == target.size { return [.move(target.origin)] }
        if old.origin == target.origin { return [.resize(target.size)] }
        let intermediate = CGSize(width: min(old.width, target.width), height: min(old.height, target.height))
        var result: [FrameWrite] = []
        if intermediate != old.size { result.append(.resize(intermediate)) }
        result.append(.move(target.origin))
        if intermediate != target.size { result.append(.resize(target.size)) }
        return result
    }
}

/// One writer per native window for the duration of a drag. A slow application
/// can have at most one write in progress and one replaceable destination.
/// Only the worker reads or changes the last successfully written bounds.
final class LiveFrameWriter: @unchecked Sendable {
    typealias Write = @Sendable (_ previous: CGRect?, _ destination: CGRect) -> Bool
    private let queue = DispatchQueue(label: "com.elonehoo.Meld.frame", qos: .userInteractive)
    private let lock = NSLock()
    private var pending: CGRect?
    private var scheduled = false
    private var closed = false
    private var previous: CGRect?
    private let write: Write

    init(initial: CGRect, write: @escaping Write) {
        previous = initial
        self.write = write
    }

    func submit(_ destination: CGRect) {
        lock.withLock {
            guard !closed else { return }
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

    /// Discard stale inputs before waiting for the in-flight write. The full
    /// checked placement on release must always be the final write.
    func cancel() {
        lock.withLock {
            closed = true
            pending = nil
        }
    }

    func waitForCompletion() { queue.sync {} }
}
