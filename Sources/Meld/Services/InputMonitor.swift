import AppKit
import MeldCore

struct WindowDrag {
    let id: String
    let start: CGPoint
    let original: CGRect
    let group: Set<String>
    let inGroup: Bool
    private let followsGroup: Bool
    private let canResize: Bool
    private let canMove: Bool
    private(set) var moving = false
    private(set) var liveFrame: CGRect?
    private var target: String?
    private var entered: TimeInterval = 0

    init(id: String, start: CGPoint, original: CGRect, group: Set<String> = [], inGroup: Bool? = nil,
         canResize: Bool = false, canMove: Bool = true, dragMember: Bool = false) {
        self.id = id
        self.start = start
        self.original = original
        self.group = group
        let grouped = inGroup ?? !group.isEmpty
        self.inGroup = grouped
        self.followsGroup = grouped && !dragMember
        self.canResize = canResize
        self.canMove = canMove
    }

    // Windows arrive front to back. Never reach through a foreground window
    // to a covered resize handle. macOS accepts drags just outside the frame.
    static func begin(at point: CGPoint, windows: [ManagedWindow], plans: [Plan],
                      dragMerge: Bool, optionPressed: Bool = false, current: (String) -> CGRect?) -> WindowDrag? {
        let margin: CGFloat = 8
        for window in windows where window.onScreen && !window.minimized {
            let plan = plans.first { $0.targets[window.id] != nil }
            let target = plan?.targets[window.id]
            func near(_ rect: CGRect) -> Bool {
                rect.insetBy(dx: -margin, dy: -margin).contains(point)
            }
            guard near(window.frame) || target.map(near) == true else { continue }
            // A recent group change may have moved a window since the last scan.
            let frame = target != nil && target != window.frame ? current(window.id) ?? window.frame : window.frame
            guard near(frame) else { continue }
            let projected = plan?.projected.first { $0.windows.contains(window.id) }
            let grouped = projected != nil
            let edge = grouped && !frame.insetBy(dx: margin, dy: margin).contains(point)
            let nearTitle = frame.contains(point) && point.y > frame.maxY - min(frame.height / 2, 96)
            let group = Set(projected?.windows ?? [])
            let move = nearTitle && (dragMerge || grouped)
            guard edge || move else { return nil }
            return WindowDrag(id: window.id, start: point, original: frame, group: group, inGroup: grouped,
                              canResize: edge, canMove: move, dragMember: dragMerge && optionPressed)
        }
        return nil
    }

    func canMerge(dragMerge: Bool, requireOption: Bool, optionPressed: Bool) -> Bool {
        dragMerge && !followsGroup && (optionPressed || (!requireOption && !inGroup))
    }

    // Option held before a title-strip drag can trigger the tile preview on
    // the very first drag event, before the first display-link sample.
    var startsOnTitleStrip: Bool {
        canMove && !canResize && original.contains(start) && original.maxY - start.y <= 16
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
        // A container has to follow before the window leaves it. Merging waits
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

/// WindowManager shows the tile outline during the drag, well before mouse-up.
/// Option extends its hot zones into the interior. Always pick the group with
/// the real pointer location, even when keeping a native drag off the edge.
struct MergeZone {
    let display: CGRect
    let target: CGRect
    let requiresOption: Bool

    func previewDrag(at point: CGPoint, option: Bool) -> CGPoint? {
        adjusted(point, option: option, margin: 40)
    }

    func finalDrag(at point: CGPoint, option: Bool) -> CGPoint? {
        adjusted(point, option: option, margin: 100)
    }

    private func adjusted(_ point: CGPoint, option: Bool, margin: CGFloat) -> CGPoint? {
        guard target.contains(point), display.contains(point), option || !requiresOption else { return nil }
        let inset = min(margin, display.width / 4, display.height / 4)
        let inner = display.insetBy(dx: inset, dy: inset)
        guard option || !inner.contains(point) else { return nil }
        return CGPoint(x: min(inner.maxX, max(inner.minX, point.x)),
                       y: min(inner.maxY, max(inner.minY, point.y)))
    }
}

@MainActor
final class InputMonitor: NSObject {
    private struct Proposal {
        let display: Display
        let target: String
        let bounds: CGRect
        let joining: Bool
        let key: String
    }

    private unowned let store: MeldStore
    private var handler: Any?
    private var localHandler: Any?
    private var drag: WindowDrag?
    private var link: CADisplayLink?
    private var forecast = DragForecast()
    private var placement: Task<Void, Never>?
    private var dragTap: CFMachPort?
    private var mergeZone: MergeZone?
    private var adjustedDrag = false
    private var stationaryPoint: CGPoint?
    private var releasedOver: Proposal?
    private var primaryHeight: CGFloat = 0
    private var waitingForUp = false
    private(set) var settlingID: String?
    var tracking: Bool { drag?.moving == true || drag?.liveFrame != nil }

    init(store: MeldStore) {
        self.store = store
        super.init()
    }

    func start() {
        stop()
        localHandler = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .magnify]) { [weak self] event in
            self?.handle(event)
            return event
        }
        handler = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .magnify]) {
            [weak self] event in self?.handle(event)
        }
    }

    func stop() {
        cancelPlacement()
        if let handler { NSEvent.removeMonitor(handler) }
        if let localHandler { NSEvent.removeMonitor(localHandler) }
        handler = nil
        localHandler = nil
        clear()
    }

    private func clear() {
        let previous = drag
        disarmDrag()
        releasedOver = nil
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
        // A fast drag can be several dozen points ahead by the time the
        // asynchronous global monitor receives mouse-down.
        let point = event.cgEvent.flatMap { event -> CGPoint? in
            guard let height = NSScreen.screens.first?.frame.maxY else { return nil }
            return CGPoint(x: event.location.x, y: height - event.location.y)
        } ?? NSEvent.mouseLocation
        switch event.type {
        case .leftMouseDown:
            clear()
            drag = WindowDrag.begin(at: point, windows: store.windows, plans: Array(store.arrangement.plans.values),
                                    dragMerge: store.options.dragMerge, optionPressed: event.modifierFlags.contains(.option),
                                    current: store.access.liveFrame)
            guard let drag else { return }
            if drag.startsOnTitleStrip, event.modifierFlags.contains(.option),
               let next = target(at: point, flags: .option) {
                armDrag(over: next)
            }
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
        let held = NSEvent.pressedMouseButtons & 1 != 0
        // Button state can change one tick before the release reaches our tap.
        if !held, dragTap != nil, releasedOver == nil, !waitingForUp {
            waitingForUp = true
            return
        }
        // Our filtered drag events no longer carry Option. The hardware
        // state still reflects the user's key, including a mid-drag change.
        let flags: NSEvent.ModifierFlags = CGEventSource.flagsState(.hidSystemState).contains(.maskAlternate) ? .option : []
        sample(NSEvent.mouseLocation, flags: flags, held: held)
    }

    private func sample(_ point: CGPoint, flags: NSEvent.ModifierFlags, held: Bool) {
        guard var candidate = drag else { return }
        guard store.authorized, !store.stopped else { clear(); return }
        let id = candidate.id
        let starting = candidate.liveFrame == nil
        candidate.observe(point, frame: held || starting ? store.access.liveFrame(id) : store.access.currentFrame(id))
        if candidate.moving || candidate.liveFrame != nil { cancelPlacement() }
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
        let drop = releasedOver ?? (candidate.moving ? proposal(point, flags: flags) : nil)
        // Invalidate before changing any frames so a later mouseUp is a no-op.
        clear()
        guard candidate.moving, WindowAccess.trusted else { return }
        if let drop {
            merge(candidate, with: drop.target, on: drop.display)
        } else if candidate.inGroup {
            // An Option-drag dropped outside any merge target keeps its group.
            guard let actual = store.access.currentFrame(id) else { return }
            if let source = store.displays.owner(of: candidate.original) { store.selected = source.id }
            store.trackNativeResize(id: id, original: candidate.original, actual: actual, finished: true)
        }
    }

    private func cancelPlacement() {
        guard let placement else { return }
        placement.cancel()
        store.overlays.hidePreview()
        finishPlacement()
    }

    private func finishPlacement() {
        if let id = settlingID, !store.stopped,
           !store.desktops.values.contains(where: { $0.state.groupID(for: id) != nil }) {
            store.arrangement.forget(id)
        }
        placement = nil
        settlingID = nil
    }

    func merge(_ candidate: WindowDrag, with target: String, on display: Display) {
        let id = candidate.id
        guard store.window(id) != nil, store.window(target) != nil else { return }
        cancelPlacement()
        store.selected = display.id
        guard store.authorized else {
            store.attachWindow(id, to: target, activate: true)
            return
        }

        // Compute the pane including splits, without publishing a new tab over
        // a window that is still at the mouse-up position.
        let group = store.state.groupID(for: target)
        let outer = group == nil ? store.access.publishedFrame(target).map {
            GroupFrame.fit(GroupFrame.enclosing($0), inside: store.canvas)
        } : nil
        var proposed = store.state
        proposed.attach(id, to: target, frame: outer, in: store.canvas)
        let visible = Set(store.visibleIDs).union([id])
        let plan = store.arrangement.plan(proposed, on: display, visible: visible, inset: MeldStore.margin)
        guard let destination = plan.targets[id] else { return }

        store.arrangement.remember(id, frame: candidate.original)
        settlingID = id
        placement = Task { [weak self, weak store] in
            guard let self, let store else { return }
            defer {
                if !Task.isCancelled {
                    self.finishPlacement()
                    store.scheduleRefresh()
                }
            }
            let arrived = await self.position(id, at: destination, target: target)
            guard !Task.isCancelled, store.authorized, !store.stopped, !store.resizing,
                  store.displays.contains(display),
                  store.desktops[display.id]?.state.groupID(for: target) == group,
                  store.window(id)?.onScreen == true, store.window(target)?.onScreen == true else { return }
            guard arrived else {
                store.toast("窗口暂时无法加入，请稍后重试")
                return
            }
            store.selected = display.id
            store.attachWindow(id, to: target, activate: true)
            await self.verifyDrop(id, on: display, destination: destination)
        }
    }

    private func position(_ id: String, at destination: CGRect, target: String) async -> Bool {
        let start = ContinuousClock.now
        let deadline = start + .seconds(30)
        defer { if !Task.isCancelled { store.overlays.hidePreview() } }
        var attempts = 0
        var sameSize = 0
        var previous: CGRect?
        while !Task.isCancelled, .now < deadline, !store.resizing,
              store.access.publishedFrame(target) != nil, let actual = store.access.publishedFrame(id) {
            if actual == destination { return true }
            if start.duration(to: .now) > .milliseconds(220) {
                store.overlays.showPendingDrop(in: destination)
            }
            let result = await store.access.placeForDrop(destination, id: id)
            if Task.isCancelled { return false }
            if store.access.publishedFrame(id) == destination { return true }
            // Give WindowServer a frame to present the change. A repeated
            // minimum size still needs the normal group accommodation logic.
            if let result, result == previous, result == actual, result != destination,
               abs(result.minX - destination.minX) <= 2, abs(result.maxY - destination.maxY) <= 2 {
                sameSize += 1
                if sameSize >= 3 { return true }
            } else { sameSize = 0 }
            previous = result
            attempts += 1
            let delay = result == destination && attempts <= 2 ? 12 : min(160, attempts * 25)
            try? await Task.sleep(for: .milliseconds(delay))
        }
        return false
    }

    // Window tiling and app activation can finish after a successful AX
    // write. Correct that late frame without resizing the whole group to it.
    private func verifyDrop(_ id: String, on display: Display, destination: CGRect) async {
        for delay in [16, 32, 50, 75, 100, 150, 200, 250] {
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled, !store.resizing, !store.stopped, store.authorized,
                  let plan = store.arrangement.plans[display.id],
                  plan.active.contains(id), plan.targets[id] == destination,
                  let actual = store.access.publishedFrame(id) else { return }
            if actual != destination {
                _ = await store.access.placeForDrop(destination, id: id)
            }
        }
    }

    private func showProposal(_ point: CGPoint, flags: NSEvent.ModifierFlags) {
        // Watch a potential destination before Option is pressed. The system
        // can start its tile preview on the modifier change alone.
        guard let next = target(at: point, flags: .option) else {
            drag?.hovering(nil)
            disarmDrag()
            store.overlays.hidePreview()
            return
        }
        armDrag(over: next)
        let option = flags.contains(.option)
        let eligible = option || mergeZone?.requiresOption == false
        let ready = drag?.hovering(eligible ? next.key : nil) == true
        if eligible {
            // A short drag may already be stationary when we identify the
            // target, or Option may be pressed after the pointer has stopped.
            // Refresh that native drag once. Never post on every display tick.
            if dragTap != nil, !adjustedDrag, stationaryPoint == point,
               mergeZone?.previewDrag(at: point, option: option) != nil {
                refreshStationaryDrag(at: point)
            }
            stationaryPoint = point
        } else { stationaryPoint = nil }
        if ready {
            store.overlays.preview(next.bounds.insetBy(dx: 6, dy: 6), joining: next.joining)
        } else { store.overlays.hidePreview() }
    }

    /// No key-down, key-up or mouse-down events. Observe modifier changes
    /// only for the duration of a drag over a possible destination.
    private func armDrag(over next: Proposal) {
        let armed = mergeZone != nil
        mergeZone = MergeZone(display: next.display.frame, target: next.bounds,
                              requiresOption: store.options.requireOption || drag?.inGroup == true)
        guard !armed else { return }
        guard CGPreflightPostEventAccess(), let height = NSScreen.screens.first?.frame.maxY else { return }
        primaryHeight = height
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: (1 << CGEventType.leftMouseDragged.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
                | (1 << CGEventType.flagsChanged.rawValue),
            callback: { proxy, type, event, context in
                if (type == .leftMouseDragged || type == .leftMouseUp || type == .flagsChanged), let context {
                    MainActor.assumeIsolated {
                        let monitor = Unmanaged<InputMonitor>.fromOpaque(context).takeUnretainedValue()
                        monitor.handleNativeDrag(event, proxy: proxy)
                    }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return } // Keep the normal placement and verification fallback.
        dragTap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func disarmDrag() {
        if let dragTap { CFMachPortInvalidate(dragTap) }
        dragTap = nil
        mergeZone = nil
        adjustedDrag = false
        stationaryPoint = nil
        waitingForUp = false
    }

    private func refreshStationaryDrag(at point: CGPoint) {
        guard let current = CGEvent(source: nil), NSEvent.pressedMouseButtons & 1 != 0,
              hypot(current.location.x - point.x, current.location.y - (primaryHeight - point.y)) < 1,
              let update = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged,
                                   mouseCursorPosition: current.location, mouseButton: .left) else { return }
        update.flags = CGEventSource.flagsState(.hidSystemState)
        adjustedDrag = true
        update.post(tap: .cgSessionEventTap)
    }

    private func handleNativeDrag(_ event: CGEvent, proxy: CGEventTapProxy) {
        guard let zone = mergeZone, releasedOver == nil, let drag,
              store.authorized, !store.stopped, !store.resizing else { return }
        let point = CGPoint(x: event.location.x, y: primaryHeight - event.location.y)
        let option = event.flags.contains(.maskAlternate)
        if !drag.moving {
            // Never redirect the pointer before observing a real window move.
            // Keep the initial title-strip guard short for clicks on controls.
            if event.type == .leftMouseDragged, option, drag.startsOnTitleStrip,
               hypot(point.x - drag.start.x, point.y - drag.start.y) <= 24,
               zone.target.contains(point) {
                event.flags.remove(.maskAlternate)
                adjustedDrag = true
            }
            return
        }
        if event.type == .flagsChanged {
            guard option, zone.target.contains(point), zone.display.contains(point),
                  NSEvent.pressedMouseButtons & 1 != 0,
                  event.flags.intersection([.maskControl, .maskShift, .maskCommand]).isEmpty else { return }
            event.flags.remove(.maskAlternate)
            return
        }
        if event.type == .leftMouseDragged {
            guard let end = zone.previewDrag(at: point, option: option) else {
                adjustedDrag = false
                return
            }
            adjustedDrag = true
            event.flags.remove(.maskAlternate)
            if end != point {
                // Keep the actual pointer at the physical location. The
                // preceding drag alone stays outside the system's hot zone.
                postDrag(event, at: end, proxy: proxy)
                event.type = .mouseMoved
                event.setIntegerValueField(.mouseEventDeltaX, value: 0)
                event.setIntegerValueField(.mouseEventDeltaY, value: 0)
            }
            return
        }

        // If the pointer left, or the user released before the dwell, the
        // system must receive the original drag with its original modifiers.
        guard let drop = proposal(point, flags: option ? .option : []) else {
            if adjustedDrag { postDrag(event, at: point, proxy: proxy) }
            return
        }
        releasedOver = drop
        guard let end = zone.finalDrag(at: point, option: option) else { return }
        event.flags.remove(.maskAlternate)
        postDrag(event, at: end, proxy: proxy)
        if end != point, let restore = event.copy() {
            restore.type = .mouseMoved
            restore.setIntegerValueField(.mouseEventDeltaX, value: 0)
            restore.setIntegerValueField(.mouseEventDeltaY, value: 0)
            restore.tapPostEvent(proxy)
        }
    }

    private func postDrag(_ event: CGEvent, at point: CGPoint, proxy: CGEventTapProxy) {
        guard let last = event.copy() else { return }
        last.type = .leftMouseDragged
        last.location = CGPoint(x: point.x, y: primaryHeight - point.y)
        last.setIntegerValueField(.mouseEventDeltaX, value: 0)
        last.setIntegerValueField(.mouseEventDeltaY, value: 0)
        last.tapPostEvent(proxy)
    }

    private func proposal(_ point: CGPoint, flags: NSEvent.ModifierFlags) -> Proposal? {
        let next = target(at: point, flags: flags)
        return drag?.hovering(next?.key) == true ? next : nil
    }

    private func target(at point: CGPoint, flags: NSEvent.ModifierFlags) -> Proposal? {
        guard let current = drag, let display = store.displays.first(where: { $0.frame.contains(point) }),
              current.canMerge(dragMerge: store.options.dragMerge, requireOption: store.options.requireOption,
                               optionPressed: flags.contains(.option)) else { return nil }
        let plan = store.arrangement.plans[display.id]
        for other in store.windows where other.onScreen && other.id != current.id &&
            !current.group.contains(other.id) && store.displays.owner(of: other.frame) == display {
            let existing = plan?.projected.first { $0.windows.contains(other.id) }
            let bounds = existing?.frame ?? other.frame
            guard bounds.contains(point) else { continue }
            let key = existing?.id.uuidString ?? other.id
            return Proposal(display: display, target: other.id, bounds: bounds, joining: existing != nil, key: key)
        }
        return nil
    }
}
