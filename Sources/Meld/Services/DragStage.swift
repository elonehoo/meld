import AppKit
import MeldCore
import QuartzCore

/// macOS doesn't let an app draw inside another app's window, and every app
/// moves and lays out its own window in its own time. So during a drag they
/// aren't involved at all. One transparent window draws each container with a
/// stand-in for its apps, which makes every pointer sample a single
/// transaction that can't tear or wait. The real windows leave the screen
/// before the first step and come back once, in their final frame.
@MainActor
final class DragStage {
    let display: Display
    private unowned let store: MeldStore
    private let base: Plan
    private var latest: Plan
    private let panel: NSPanel
    private let board = NSView()
    private var cards: [UUID: StageCard] = [:]
    /// The app window the pointer is moving or resizing itself, if any.
    private var following: String?
    private let pictures: Bool
    private var captures: [Task<Void, Never>] = []
    private var awaited = Set<String>()
    private var asked: CFTimeInterval = 0
    private var visible = false
    private var ended = false
    private var watchdog: Timer?
    private var lastInput = CACurrentMediaTime()

    /// False while the pointer is down but hasn't moved far enough for a drag.
    var lifted: Bool { cards.values.contains { $0.state != .resting } }

    init(panel: NSPanel, display: Display, plan: Plan, store: MeldStore) {
        self.panel = panel
        self.display = display
        self.store = store
        base = plan
        latest = plan
        pictures = store.options.pictures == true && WindowCapture.allowed
        panel.animationBehavior = .none
        // The pointer belongs to the window that received the mouse-down.
        panel.disableCursorRects()
        board.wantsLayer = true
        board.setAccessibilityHidden(true)
        panel.contentView = board
    }

    // MARK: Lifting

    /// Mouse-down. Do everything that takes time now, before the pointer has
    /// moved far enough.
    func prepare(_ ids: Set<UUID>) {
        var targets = [WindowCapture.Target]()
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        for tile in base.layout.tiles where ids.contains(tile.id) && cards[tile.id] == nil {
            let group = base.groups[tile.id]
            let windows = (group?.pair ?? [tile.active]).filter { $0 != following }.compactMap(store.window)
            let focused = windows.first { $0.id == store.focused && $0.pid == front }?.id
            let card = StageCard(windows: windows, focused: focused, panel: group == nil ? nil : store.overlays.groups[tile.id])
            card.alphaValue = 0
            cards[tile.id] = card
            board.addSubview(card)
            card.place(tile.frame, group: group, origin: display.frame.origin)
            targets += windows.compactMap { store.captureTarget($0.id) }
        }
        appear()
        guard pictures, !targets.isEmpty else { return }
        asked = CACurrentMediaTime()
        awaited.formUnion(targets.map(\.id))
        captures.append(Task { [weak self] in
            let pictures = await WindowCapture.pictures(of: targets)
            guard let self, !self.ended else { return }
            self.awaited.subtract(targets.map(\.id))
            for (id, picture) in pictures {
                for card in self.cards.values { card.panes[id]?.picture = picture }
            }
            // With all its pictures a card can't be told from the windows, so
            // it can take their place before the drag starts.
            for id in ids where self.cards[id]?.isFaithful == true { self.cards[id]?.reveal() }
        })
    }

    func follow(_ plan: Plan, following: String?) {
        guard !ended else { return }
        lastInput = CACurrentMediaTime()
        latest = plan
        if let following { self.following = following }
        let fresh = plan.changed(since: base).filter { id in
            guard cards[id]?.state ?? .resting == .resting else { return false }
            // A plain window that is moved by its own app needs no stand-in.
            return base.groups[id] != nil || base.layout.tiles.first { $0.id == id }?.active != self.following
        }
        if !fresh.isEmpty {
            prepare(fresh)
            lift(fresh)
        }
        render()
    }

    private func lift(_ ids: Set<UUID>) {
        for id in ids { cards[id]?.state = .leaving }
        if watchdog == nil { watch() }
        Task {
            while waiting { try? await Task.sleep(for: .milliseconds(4)) }
            guard !ended else { return }
            let shown = ids.compactMap { cards[$0]?.reveal() }.max() ?? 0
            CATransaction.flush()
            // The stand-ins must be on their way to the display before
            // anything disappears underneath them.
            try? await Task.sleep(for: .seconds(max(0, shown + refresh - CACurrentMediaTime())))
            guard !ended else { return }
            let leaving = sendAway(ids)
            // An app answers before its window has left the display. One that
            // doesn't answer at all must not hold up the pointer.
            await wait(following == nil ? 0.06 : 0) { self.ended || !leaving.contains(where: self.isAt) }
            open(ids)
        }
    }

    /// Starting a few frames later is better than a flash of a blank pane,
    /// unless the user's own window is already on its way.
    private var waiting: Bool {
        !ended && following == nil && !awaited.isEmpty && CACurrentMediaTime() - asked < 0.2
    }

    /// Nothing can be seen until a stand-in is revealed. New windows and their
    /// contents take longer to reach the display than a change of opacity.
    private func appear() {
        board.layoutSubtreeIfNeeded()
        guard !visible else { return }
        visible = true
        if let following, let number = store.access.number(for: following) {
            panel.level = .normal
            panel.order(.below, relativeTo: Int(number))
        } else if store.controlVisible, let tile = base.layout.tiles.first(where: { cards[$0.id] != nil }),
                  let number = store.overlays.groups[tile.id]?.frontNumber ?? store.access.number(for: tile.active).map(Int.init) {
            // The miniature is being dragged. Don't cover the panel it is in.
            panel.level = .normal
            panel.order(.above, relativeTo: number)
        } else {
            panel.orderFrontRegardless()
        }
    }

    private var refresh: CFTimeInterval {
        let screen = NSScreen.screens.first { $0.frame == display.frame }
        return 1 / Double(max(60, screen?.maximumFramesPerSecond ?? 60))
    }

    private func sendAway(_ ids: Set<UUID>) -> [String: CGRect] {
        var frames = [String: CGRect]()
        for tile in base.layout.tiles where ids.contains(tile.id) {
            for id in tile.windows where id != following { frames[id] = base.targets[id] }
        }
        store.arrangement.sendAway(frames, from: display, displays: store.displays)
        return frames
    }

    /// Asks the window server, not the app. Compares the top left corner,
    /// because a terminal, for example, rounds its size to whole characters.
    private func isAt(_ id: String, _ frame: CGRect) -> Bool {
        guard store.access.number(for: id) != nil, let now = store.access.liveFrame(id) else { return false }
        return abs(now.minX - frame.minX) < 2 && abs(now.maxY - frame.maxY) < 2
    }

    private func wait(_ limit: TimeInterval, until ready: () -> Bool) async {
        let end = CACurrentMediaTime() + limit
        while CACurrentMediaTime() < end, !ready() { try? await Task.sleep(for: .milliseconds(4)) }
    }

    /// From now on the stand-ins are on their own and follow the pointer.
    private func open(_ ids: Set<UUID>) {
        let ready = ids.filter { cards[$0]?.state == .leaving }
        guard !ended, !ready.isEmpty else { return }
        for id in ready {
            cards[id]?.reveal()
            cards[id]?.state = .open
        }
        store.overlays.conceal(ready)
        render()
    }

    private func render() {
        guard !ended else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for tile in latest.layout.tiles {
            guard let card = cards[tile.id], card.state == .open else { continue }
            card.place(tile.frame, group: latest.groups[tile.id], origin: display.frame.origin)
        }
        CATransaction.commit()
    }

    // MARK: Landing

    /// Shows the last frame before the apps are placed. That can take a moment.
    func settle() {
        open(Set(cards.keys))
        render()
        board.layoutSubtreeIfNeeded()
        CATransaction.flush()
    }

    /// The apps have agreed to come back underneath. Wait until their windows
    /// have reached the display, then fade, because an app may need another
    /// moment to draw its new size.
    func land(on plan: Plan?) {
        guard end(), visible else { return }
        for card in cards.values { card.state = .landed }
        let returning = cards.values.flatMap(\.panes.keys)
        Task {
            await wait(0.25) {
                // Another command may already have given them a new place.
                let targets = self.store.arrangement.plans[self.display.id]?.targets ?? [:]
                return returning.allSatisfy { id in targets[id].map { self.isAt(id, $0) } ?? true }
            }
            try? await Task.sleep(for: .seconds(refresh * 2))
            fade(to: plan)
        }
    }

    private func fade(to plan: Plan?) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true
            // An app with a minimum size can leave its group larger than asked.
            for tile in plan?.layout.tiles ?? [] {
                cards[tile.id]?.place(tile.frame, group: plan?.groups[tile.id], origin: display.frame.origin)
            }
            board.animator().alphaValue = 0
        }, completionHandler: { [panel] in panel.orderOut(nil) })
    }

    func remove() {
        if end() { panel.orderOut(nil) }
    }

    private func end() -> Bool {
        guard !ended else { return false }
        ended = true
        watchdog?.invalidate()
        captures.forEach { $0.cancel() }
        return true
    }

    /// A gesture can end without a mouse-up, for example when the system takes
    /// over the pointer. Never leave windows waiting off the screen.
    private func watch() {
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, !self.ended else { timer.invalidate(); return }
                guard NSEvent.pressedMouseButtons & 1 == 0, self.store.magnification == nil,
                      CACurrentMediaTime() - self.lastInput > 1.5 else { return }
                self.store.finishDrag(on: self.display)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }
}

/// The shadow and the outline macOS adds to a window, so nothing changes when
/// the stage takes over. The values are fitted to recordings of the display.
/// The superview casts the shadow, because it belongs below the contents.
@MainActor
private final class WindowEdge: NSView {
    enum Style { case container, window, focusedWindow }
    private let style: Style
    private let visible = CALayer()
    private let line = CALayer()
    private let rim = CALayer()
    private let foot = CALayer()

    init(_ style: Style) {
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        visible.masksToBounds = true
        for part in [line, rim] {
            part.cornerCurve = .continuous
            visible.addSublayer(part)
        }
        for part in [visible, foot] { layer?.addSublayer(part) }
    }

    required init?(coder: NSCoder) { fatalError("WindowEdge is created programmatically") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        update()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        update()
    }

    private func update() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let (shadow, radius, drop, tone): (Float, CGFloat, CGFloat, CGFloat) = switch style {
        case .container: (dark ? 0.3 : 0.22, 7.5, 4, dark ? 0.855 : 0.275)
        case .window: (dark ? 0.45 : 0.22, 8, 7, dark ? 0.855 : 0.13)
        case .focusedWindow: (dark ? 0.7 : 0.4, 20, 18, dark ? 0.96 : 0.145)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.borderColor = CGColor(gray: 0, alpha: tone)
        foot.backgroundColor = line.borderColor
        rim.borderColor = CGColor(gray: 1, alpha: dark ? 0.08 : 0.1)
        superview?.layer?.shadowOpacity = shadow
        superview?.layer?.shadowRadius = radius
        superview?.layer?.shadowOffset = CGSize(width: 0, height: -drop)
        CATransaction.commit()
    }

    /// The outline is one pixel around the window and one just inside it.
    func surround(_ rect: CGRect, radius: CGFloat) {
        trace(rect, radius: radius, within: rect)
        superview?.layer?.shadowPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// The outline of a container ends where that of its apps begins. It only
    /// shows again between two of them, at the bottom.
    func surround(strip: CGRect, floor: CGRect, radius: CGFloat) {
        trace(strip, radius: radius, within: strip.divided(atDistance: GroupFrame.header + radius, from: .maxYEdge).slice)
        let pixel = rim.borderWidth
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        foot.frame = CGRect(x: floor.minX + 2 * radius, y: floor.minY - pixel, width: floor.width - 4 * radius, height: pixel)
            .offsetBy(dx: -frame.minX, dy: -frame.minY)
        let shape = CGMutablePath(roundedRect: strip, cornerWidth: radius, cornerHeight: radius, transform: nil)
        shape.addRect(floor)
        superview?.layer?.shadowPath = shape
        CATransaction.commit()
    }

    private func trace(_ rect: CGRect, radius: CGFloat, within area: CGRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 2)
        frame = area.insetBy(dx: -pixel, dy: -pixel)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        visible.frame = bounds
        line.frame = rect.insetBy(dx: -pixel, dy: -pixel).offsetBy(dx: -frame.minX, dy: -frame.minY)
        rim.frame = line.frame.insetBy(dx: pixel, dy: pixel)
        line.cornerRadius = radius + pixel
        rim.cornerRadius = radius
        for part in [line, rim] { part.borderWidth = pixel }
        CATransaction.commit()
    }
}

/// One tile of the layout, drawn with the same views as the real container.
@MainActor
private final class StageCard: NSView {
    enum State { case resting, leaving, open, landed }
    /// Unless it is open the card covers the real windows, whose shadows are
    /// still visible around it. Its own would add to them.
    var state = State.resting { didSet { clipsToBounds = state != .open } }
    private(set) var panes: [String: StagePane] = [:]
    private let edge = WindowEdge(.container)
    private let joint = StripCorners(frame: .zero)
    private let light = EdgeLight(frame: .zero)
    private var highlight: Rim?
    private var surface: GroupSurface?
    private var header: StillHeader?
    private var content: [String: CGRect] = [:]
    private var shown: CFTimeInterval?

    init(windows: [ManagedWindow], focused: String?, panel original: GroupPanel?) {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        if let original {
            layer?.cornerRadius = GroupFrame.radius
            layer?.cornerCurve = .continuous
            highlight = original.shell.highlight
            let surface = GroupSurface(frame: .zero)
            for part in [surface, edge] { addSubview(part) }
            self.surface = surface
        }
        // The focused window is in front and casts its shadow on the others.
        for window in windows.sorted(by: { $1.id == focused && $0.id != focused }) {
            let pane = StagePane(icon: window.icon, focused: window.id == focused)
            panes[window.id] = pane
            addSubview(pane)
        }
        if let original {
            let header = StillHeader(copying: original.header)
            for part in [joint, header, light] { addSubview(part) }
            self.header = header
        }
    }

    required init?(coder: NSCoder) { fatalError("StageCard is created programmatically") }

    var isFaithful: Bool { panes.values.allSatisfy { $0.picture != nil } }

    /// Returns when it was first shown. Changes only fade from then on.
    @discardableResult
    func reveal() -> CFTimeInterval {
        if let shown { return shown }
        layoutSubtreeIfNeeded()
        alphaValue = 1
        for pane in panes.values { pane.fades = true }
        let now = CACurrentMediaTime()
        shown = now
        return now
    }

    func place(_ frame: CGRect, group: GroupFrame?, origin: CGPoint) {
        let spot = CGPoint(x: frame.minX - origin.x, y: frame.minY - origin.y)
        let inner = panes.reduce(into: [String: CGRect]()) { result, pane in
            result[pane.key] = (group?.panes[pane.key] ?? frame).offsetBy(dx: -frame.minX, dy: -frame.minY)
        }
        guard self.frame.size != frame.size || content != inner else {
            if self.frame.origin != spot { setFrameOrigin(spot) }
            return
        }
        content = inner
        self.frame = CGRect(origin: spot, size: frame.size)
        for (id, rect) in inner { panes[id]?.frame = rect }
        guard let surface, let group else { return }
        edge.surround(strip: GroupSurface.strip(in: bounds), floor: GroupSurface.floor(in: bounds), radius: GroupFrame.radius)
        joint.frame = StripCorners.area(in: group).offsetBy(dx: -frame.minX, dy: -frame.minY)
        joint.show(group)
        surface.frame = bounds
        surface.configure(group, minimum: .zero)
        header?.frame = group.strip.offsetBy(dx: -frame.minX, dy: -frame.minY)
        light.frame = bounds
        light.show(highlight, around: bounds)
    }
}

/// The stand-in for one app. At its original size it is a picture of the
/// window. Any other size is only suggested, since the app lays out its
/// content for that size once the drag has ended.
@MainActor
final class StagePane: NSView {
    private let body = CALayer()
    private let sharp = CALayer()
    private let soft = CALayer()
    private let badge = CALayer()
    private let icon: NSImage?
    private let edge: WindowEdge
    private var original: CGSize?
    private var fill: CGColor?
    private(set) var suggested = false
    var fades = false

    var picture: WindowPicture? {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sharp.contents = picture?.sharp
            soft.contents = picture?.soft
            CATransaction.commit()
            needsLayout = true
        }
    }

    init(icon: NSImage?, focused: Bool) {
        self.icon = icon
        edge = WindowEdge(focused ? .focusedWindow : .window)
        super.init(frame: .zero)
        wantsLayer = true
        body.cornerCurve = .continuous
        soft.opacity = 0
        badge.opacity = 0
        layer?.addSublayer(body)
        for part in [sharp, soft, badge] { body.addSublayer(part) }
        addSubview(edge)
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("StagePane is created programmatically") }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if original == nil, size.width > 0 { original = size }
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        badge.contentsScale = scale
        badge.contents = icon?.layerContents(forContentsScale: scale)
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance { fill = NSColor.controlBackgroundColor.cgColor }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let original = original ?? bounds.size
        let resized = abs(bounds.width - original.width) > 1 || abs(bounds.height - original.height) > 1
        let covered = resized || picture == nil
        let radius = min(picture?.radius ?? GroupFrame.radius, min(bounds.width, bounds.height) / 2)
        let side = min(96, max(32, min(bounds.width, bounds.height) * 0.2)).rounded()
        edge.surround(bounds, radius: radius)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body.frame = bounds
        // At its original size the picture brings the window's own corners.
        body.masksToBounds = covered
        body.cornerRadius = covered ? radius : 0
        body.backgroundColor = covered ? fill : nil
        // Fills what the sharp picture doesn't reach while `soft` fades in.
        body.contents = covered ? picture?.soft : nil
        sharp.frame = CGRect(x: 0, y: bounds.height - original.height, width: original.width, height: original.height)
        soft.frame = bounds
        badge.frame = CGRect(x: (bounds.midX - side / 2).rounded(), y: (bounds.midY - side / 2).rounded(), width: side, height: side)
        CATransaction.commit()
        guard covered != suggested else { return }
        suggested = covered
        let still = !fades || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setAnimationDuration(still ? 0 : 0.18)
        soft.opacity = covered ? 1 : 0
        badge.opacity = covered ? 1 : 0
        CATransaction.commit()
    }
}

extension Plan {
    /// Tiles with a window whose container or panes have another frame in `base`.
    func changed(since base: Plan) -> Set<UUID> {
        Set(base.layout.tiles.compactMap { tile in
            guard tile.active != ViewState.desktop,
                  let now = layout.tiles.first(where: { $0.id == tile.id }) else { return nil }
            return now.frame != tile.frame || groups[tile.id]?.panes != base.groups[tile.id]?.panes ? tile.id : nil
        })
    }
}

extension ManagedWindow {
    @MainActor var icon: NSImage? {
        NSRunningApplication(processIdentifier: pid)?.icon ??
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map {
                NSWorkspace.shared.icon(forFile: $0.path)
            }
    }
}
