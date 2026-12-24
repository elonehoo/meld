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
        guard !moving, travel > (canResize ? 2 : 7), let now = frame() else { return }
        if canResize && (abs(now.width - original.width) >= 3 || abs(now.height - original.height) >= 3) {
            liveFrame = now
            return
        }
        guard canMove, travel > 7,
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

@MainActor
final class InputMonitor {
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
    private var poll: Timer?
    var tracking: Bool { drag?.moving == true || drag?.liveFrame != nil }

    init(store: MeldStore) {
        self.store = store
        gestures = PointerGestures(store: store)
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
        poll?.invalidate()
        poll = nil
        drag = nil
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
            // while a possible title-bar or edge drag is held.
            let screen = NSScreen.screens.first { $0.frame.contains(point) }
            let frequency = min(120, max(60, screen?.maximumFramesPerSecond ?? 60))
            let timer = Timer(timeInterval: 1.0 / Double(frequency), repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self, self.poll === timer else { timer.invalidate(); return }
                    self.sample(NSEvent.mouseLocation, flags: NSEvent.modifierFlags,
                                held: NSEvent.pressedMouseButtons & 1 != 0)
                }
            }
            poll = timer
            RunLoop.main.add(timer, forMode: .common)
        case .leftMouseUp:
            sample(point, flags: event.modifierFlags, held: false)
        default: break
        }
    }

    private func sample(_ point: CGPoint, flags: NSEvent.ModifierFlags, held: Bool) {
        guard var candidate = drag else { return }
        guard store.authorized, !store.stopped else { clear(); return }
        let id = candidate.id
        let previousFrame = candidate.liveFrame
        candidate.observe(point, frame: held ? store.access.liveFrame(id) : store.access.currentFrame(id))
        drag = candidate
        if let actual = candidate.liveFrame {
            if previousFrame == nil, let source = store.displays.owner(of: candidate.original) {
                store.selected = source.id
            }
            if !held { clear() }
            else if previousFrame != actual {
                store.trackNativeResize(id: id, original: candidate.original, actual: actual, finished: false)
            }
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
