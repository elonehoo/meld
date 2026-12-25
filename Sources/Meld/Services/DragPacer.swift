import AppKit
import QuartzCore

/// Send the first drag sample immediately. Between refreshes, keep just the
/// most recent input. The owner samples the pointer again on mouse-up, so a
/// queued drag must never run after the final placement.
@MainActor
final class DragPacer: NSObject {
    private var link: CADisplayLink?
    private var pending: (() -> Void)?

    /// The window under the pointer is transparent during a drag, which can
    /// suspend a display link that belongs to it. Use the one of its screen.
    func request(in view: NSView, update: @escaping () -> Void) {
        if let link {
            pending = update
            link.isPaused = false
            return
        }
        let display = (view.window?.screen ?? NSScreen.main)?.displayLink(target: self, selector: #selector(tick))
        link = display
        display?.add(to: .main, forMode: .common)
        update()
    }

    @objc private func tick() {
        guard let update = pending else {
            link?.isPaused = true
            return
        }
        pending = nil
        update()
    }

    func stop() {
        link?.invalidate()
        link = nil
        pending = nil
    }
}
