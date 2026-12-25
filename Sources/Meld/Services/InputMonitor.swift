import AppKit
import MeldCore

struct WindowDrag {
    let id: String
    let start: CGPoint
    let original: CGRect
    let group: Set<String>
    private let followsGroup: Bool
    private let canResize: Bool
    private let canMove: Bool
    private(set) var moving = false
    private(set) var liveFrame: CGRect?
    private var target: String?
    private var entered: TimeInterval = 0

    init(id: String, start: CGPoint, original: CGRect, group: Set<String> = [],
         canResize: Bool = false, canMove: Bool = true, dragMember: Bool = false) {
        self.id = id
        self.start = start
        self.original = original
        self.group = group
        self.followsGroup = group.count > 1 && !dragMember
        self.canResize = canResize
        self.canMove = canMove
    }

    // Windows arrive front to back. Never reach through a foreground window
    // to a covered resize handle. macOS accepts drags just outside the frame.
    static func begin(at point: CGPoint, windows: [ManagedWindow], plans: [Plan],
                      docking: Bool, optionPressed: Bool = false, current: (String) -> CGRect?) -> WindowDrag? {
        let margin: CGFloat = 8
        for window in windows where window.onScreen && !window.minimized {
            let plan = plans.first { $0.targets[window.id] != nil }
            let target = plan?.targets[window.id]
            func near(_ rect: CGRect) -> Bool {
                rect.insetBy(dx: -margin, dy: -margin).contains(point)
            }
            guard near(window.frame) || target.map(near) == true else { continue }
            // A new split may have moved a window since the last desktop scan.
            let frame = target != nil && target != window.frame ? current(window.id) ?? window.frame : window.frame
            guard near(frame) else { continue }
            let edge = plan != nil && !frame.insetBy(dx: margin, dy: margin).contains(point)
            let nearTitle = frame.contains(point) && point.y > frame.maxY - min(frame.height / 2, 96)
            let tile = plan?.layout.tiles.first { $0.windows.contains(window.id) }
            let group = Set(tile?.windows ?? [])
            let move = nearTitle && (docking || group.count > 1)
            guard edge || move else { return nil }
            return WindowDrag(id: window.id, start: point, original: frame, group: group,
                              canResize: edge, canMove: move, dragMember: docking && optionPressed)
        }
        return nil
    }

    func canDock(docking: Bool, requireOption: Bool, optionPressed: Bool) -> Bool {
        docking && !followsGroup && (optionPressed || (!requireOption && group.count < 2))
    }

    // Follow the actual window frame, including app-enforced minimum sizes.
    // Once resizing has started even a return to the original size is a resize.
    mutating func observe(_ point: CGPoint, frame: @autoclosure () -> CGRect?) {
        if liveFrame != nil {
            if let now = frame() { liveFrame = now }
            return
        }
        let dx = point.x - start.x, dy = point.y - start.y
        let travel = hypot(dx, dy)
        // A container has to follow before the window leaves it. Docking waits
        // for a deliberate movement.
        let slack: CGFloat = followsGroup ? 3 : 7
        guard !moving, travel > (canResize ? 2 : slack), let now = frame() else { return }
        if canResize && (abs(now.width - original.width) >= 3 || abs(now.height - original.height) >= 3) {
            liveFrame = now
            return
        }
        guard canMove, travel > slack,
              abs(now.width - original.width) < 3, abs(now.height - original.height) < 3,
              hypot(now.minX - original.minX, now.minY - original.minY) > 2,
              abs(now.maxY - original.maxY - dy) < 24,
              abs(now.minX - original.minX - dx) < 24 else { return }
        moving = true
        if followsGroup { liveFrame = now }
    }

    @discardableResult
    mutating func hovering(_ center: String?, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if target != center { target = center; entered = time }
        return moving && center != nil && time - entered >= 0.36
    }
}

/// The system keeps a dragged window or edge at the pointer. What Meld draws
/// around it reaches the display a little later, so aim for where it will be.
struct DragForecast {
    /// How far ahead, in refreshes of the display.
    static let lead = 1.0
    private var trail: [(time: TimeInterval, frame: CGRect)] = []

    /// Follows a line through the last few positions. The pointer reports at
    /// its own pace, so the last two alone would make the container tremble.
    mutating func aim(_ frame: CGRect, at time: TimeInterval, refresh: TimeInterval) -> CGRect {
        if let last = trail.last, time - last.time > 0.1 { trail = [] }
        trail = trail.suffix(3) + [(time, frame)]
        guard trail.count > 2 else { return frame }
        let count = Double(trail.count)
        let middle = trail.reduce(0) { $0 + $1.time } / count
        let spread = trail.reduce(0) { $0 + pow($1.time - middle, 2) }
        guard spread > 0 else { return frame }
        func predict(_ edge: (CGRect) -> CGFloat) -> CGFloat {
            let mean = trail.reduce(0) { $0 + edge($1.frame) } / count
            let speed = trail.reduce(0) { $0 + ($1.time - middle) * (edge($1.frame) - mean) } / spread
            return (mean + speed * (time + refresh * Self.lead - middle)).rounded()
        }
        let x = predict(\.minX), y = predict(\.minY)
        guard trail.contains(where: { $0.frame.size != frame.size }) else {
            return CGRect(origin: CGPoint(x: x, y: y), size: frame.size)
        }
        return CGRect(x: x, y: y, width: predict(\.maxX) - x, height: predict(\.maxY) - y)
    }
}

@MainActor
final class InputMonitor: NSObject {
    private struct Proposal {
        let display: Display
        let edge: DockEdge
        let target: String?
        let bounds: CGRect
    }

    private unowned let store: MeldStore
    private let gestures: PointerGestures
    private var handler: Any?
    private var localHandler: Any?
    private var drag: WindowDrag?
    private var link: CADisplayLink?
    private var forecast = DragForecast()
    var tracking: Bool { drag?.moving == true || drag?.liveFrame != nil }

    init(store: MeldStore) {
        self.store = store
        gestures = PointerGestures(store: store)
        super.init()
    }

    func start() {
        stop()
        gestures.startWatching()
        localHandler = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .magnify]) { [weak self] event in
            self?.handle(event)
            return event
        }
        handler = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .magnify]) {
            [weak self] event in self?.handle(event)
        }
    }

    func stop() {
        gestures.stop()
        if let handler { NSEvent.removeMonitor(handler) }
        if let localHandler { NSEvent.removeMonitor(localHandler) }
        handler = nil
        localHandler = nil
        clear()
    }

    private func clear() {
        let previous = drag
        link?.invalidate()
        link = nil
        drag = nil
        forecast = DragForecast()
        store.overlays.hidePreview()
        if let previous, let frame = previous.liveFrame, store.authorized, !store.stopped {
            store.trackNativeResize(id: previous.id, original: previous.original, actual: frame, finished: true)
        }
    }

    private func handle(_ event: NSEvent) {
        guard store.authorized, !store.stopped else { return }
        if event.type == .magnify {
            store.handleMagnification(event)
            return
        }
        let point = NSEvent.mouseLocation
        switch event.type {
        case .leftMouseDown:
            clear()
            drag = WindowDrag.begin(at: point, windows: store.windows, plans: Array(store.arrangement.plans.values),
                                    docking: store.options.docking, optionPressed: event.modifierFlags.contains(.option),
                                    current: store.access.currentFrame)
            guard drag != nil else { return }
            // Native window tracking can swallow drag/up events. Sample only
            // while a possible title-bar or edge drag is held, and in step
            // with the display, so the container follows evenly.
            let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
            link = screen?.displayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        case .leftMouseUp:
            sample(point, flags: event.modifierFlags, held: false)
        default: break
        }
    }

    @objc private func tick() {
        sample(NSEvent.mouseLocation, flags: NSEvent.modifierFlags, held: NSEvent.pressedMouseButtons & 1 != 0)
    }

    private func sample(_ point: CGPoint, flags: NSEvent.ModifierFlags, held: Bool) {
        guard var candidate = drag else { return }
        guard store.authorized, !store.stopped else { clear(); return }
        let id = candidate.id
        let starting = candidate.liveFrame == nil
        candidate.observe(point, frame: held ? store.access.liveFrame(id) : store.access.currentFrame(id))
        drag = candidate
        if let actual = candidate.liveFrame {
            if starting, let source = store.displays.owner(of: candidate.original) { store.selected = source.id }
            guard held else { clear(); return }
            let aim = forecast.aim(actual, at: CACurrentMediaTime(), refresh: link?.duration ?? 1 / 60)
            store.trackNativeResize(id: id, original: candidate.original, actual: aim, finished: false)
            return
        }
        if held {
            if candidate.moving { showProposal(point, flags: flags) }
            return
        }
        let drop = candidate.moving ? proposal(point, flags: flags) : nil
        // Invalidate before changing any frames so a later mouseUp is a no-op.
        clear()
        guard candidate.moving, WindowAccess.trusted else { return }
        if let drop {
            store.selected = drop.display.id
            store.arrangement.remember(id, frame: candidate.original)
            if store.displays.owner(of: candidate.original)?.id != drop.display.id {
                store.windows = store.access.scan(excluding: store.options.excluded)
            }
            store.dock(id, edge: drop.edge, target: drop.target, activate: true)
        } else if candidate.group.count > 1 {
            // An Option-drag dropped outside a docking zone keeps its group.
            guard let actual = store.access.currentFrame(id) else { return }
            if let source = store.displays.owner(of: candidate.original) { store.selected = source.id }
            store.trackNativeResize(id: id, original: candidate.original, actual: actual, finished: true)
        } else if let screen = store.displays.first(where: {
            store.desktops[$0.id]?.space.state.ids.contains(id) == true
        }) {
            store.selected = screen.id
            store.detach(id, keepPosition: true)
        }
    }

    private func showProposal(_ point: CGPoint, flags: NSEvent.ModifierFlags) {
        if let next = proposal(point, flags: flags) {
            store.overlays.preview(next.edge.preview(in: next.bounds).insetBy(dx: 6, dy: 6),
                                   tabs: next.edge == .center)
        } else {
            store.overlays.hidePreview()
        }
    }

    private func proposal(_ point: CGPoint, flags: NSEvent.ModifierFlags) -> Proposal? {
        guard let current = drag, let display = store.displays.first(where: { $0.frame.contains(point) }),
              current.canDock(docking: store.options.docking, requireOption: store.options.requireOption,
                              optionPressed: flags.contains(.option)) else {
            drag?.hovering(nil)
            return nil
        }
        let frame = display.usable
        let edges: [(DockEdge, CGFloat)] = [(.left, point.x - frame.minX), (.right, frame.maxX - point.x),
                                           (.top, frame.maxY - point.y), (.bottom, point.y - frame.minY)]
        if let edge = edges.min(by: { $0.1 < $1.1 }), edge.1 < 20 {
            drag?.hovering(nil)
            return Proposal(display: display, edge: edge.0, target: nil, bounds: frame)
        }
        guard let other = store.windows.first(where: {
            $0.onScreen && $0.id != current.id && !current.group.contains($0.id) &&
                $0.frame.contains(point) && store.displays.owner(of: $0.frame) == display
        }) else {
            drag?.hovering(nil)
            return nil
        }
        let zone = DockEdge.region(at: point, in: other.frame, fraction: 0.18)
        let ready = drag?.hovering(zone == .center ? other.id : nil)
        if zone == .center && ready != true { return nil }
        let plan = store.arrangement.plans[display.id]
        let tile = plan?.layout.tiles.first { $0.windows.contains(other.id) }
        let bounds = tile?.frame ?? (zone == .center ? other.frame : frame)
        return Proposal(display: display, edge: zone, target: other.id, bounds: bounds)
    }
}
