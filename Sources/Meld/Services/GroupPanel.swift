import AppKit
import MeldCore

/// A persistent, normal-level window which sits immediately beneath its
/// visible app windows. They keep their own responders, menus and text input.
/// Unlike a floating palette the entire group can be covered by another app.
@MainActor
final class GroupPanel: NSPanel {
    let shell = GroupSurface(frame: .zero)
    let header = GroupHeader(frame: .zero)
    // A separate input surface sits just above the visible panes. Its lower
    // edge stops exactly at the native title bar. Neither window floats above
    // unrelated apps.
    private let tabs = GroupPanel.sheet()
    private let corners = GroupPanel.sheet()
    private let joint = StripCorners(frame: .zero)
    /// Take the pointer at the edges, where the apps would otherwise get it.
    private var grips: [NSPanel] = []
    private var layers: [NSPanel] { [corners, tabs] + grips }
    private weak var store: MeldStore?
    private var display = ""
    private var active = ""
    private var groupID = UUID()
    private var settle: Task<Void, Never>?

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless],
                   backing: .buffered, defer: false)
        level = .normal
        isFloatingPanel = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        isMovable = false
        hasShadow = true
        title = "Meld · 窗口组"
        acceptsMouseMovedEvents = true
        collectionBehavior = [.transient, .ignoresCycle]
        contentView = shell
        tabs.title = "Meld · 标签栏"
        tabs.contentView = header
        corners.ignoresMouseEvents = true
        corners.contentView = joint
        shell.highlighted = { [weak self] in self?.light() }
    }

    /// A transparent window among those of the apps.
    private static func sheet() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.level = .normal
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isMovable = false
        panel.hasShadow = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.transient, .ignoresCycle]
        return panel
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func orderOut(_ sender: Any?) {
        settle?.cancel()
        shell.dragPacer.stop()
        header.cancelDrag()
        for panel in layers { panel.orderOut(sender) }
        super.orderOut(sender)
    }

    func sync(_ group: GroupFrame, item: ProjectedGroup, on display: Display, store: MeldStore) {
        self.store = store
        self.active = item.active
        self.display = display.id
        self.groupID = item.id
        let groupID = item.id
        let items = item.windows.compactMap(store.window)
        let bounds = display.usable.insetBy(dx: MeldStore.margin, dy: MeldStore.margin)
        let zoom = item.zoomed || group.outer == bounds
        header.update(items: items, active: item.active, pair: group.pair, enlarged: zoom)
        header.select = { [weak store] id in
            store?.selected = display.id
            store?.select(id, activate: true)
        }
        header.detach = { [weak store] id in
            store?.selected = display.id
            store?.detach(id, activate: true)
        }
        header.reorder = { [weak store] id, target in
            store?.selected = display.id
            store?.reorderTab(id, to: target)
        }
        header.toggleSplit = { [weak store] in
            store?.selected = display.id
            store?.toggleSplit(groupID)
        }
        header.zoom = { [weak store] in
            store?.selected = display.id
            store?.toggleZoom(groupID, activate: true)
        }
        header.dissolve = { [weak store] in
            store?.selected = display.id
            store?.dissolveGroup(groupID)
        }
        header.add = { [weak self] in self?.addWindow() }
        let hold: (Bool) -> Void = { [weak store] held in
            if held { store?.overlays.prepare([groupID], on: display) } else { store?.overlays.discard() }
        }
        header.hold = hold
        shell.hold = hold
        header.move = { [weak store] delta, finished in
            guard let store else { return }
            store.selected = display.id
            let frame = group.outer.offsetBy(dx: delta.x, dy: delta.y)
            store.changeFrame(groupID, to: frame, finished: finished)
        }
        shell.resize = { [weak store] rect, finished in
            store?.selected = display.id
            store?.changeFrame(groupID, to: rect, finished: finished)
        }
        shell.slide = { [weak store] x, finished in
            store?.selected = display.id
            store?.slideDivider(groupID, to: x, finished: finished)
        }
        shell.bringForward = { [weak store] in
            store?.selected = display.id
            store?.select(item.active, activate: true)
        }
        place(group, minimum: store.minimum(for: group))
        for panel in [self] + layers { panel.alphaValue = 1 }
        let visible = group.pair ?? [item.active]
        let numbers = visible.compactMap(store.access.number)
        guard !numbers.isEmpty else { orderOut(nil); return }
        settle?.cancel()
        placeAround(numbers)
        // The window server may finish switching the front application after
        // AXRaise returns. Re-anchor once that ordering has taken effect.
        settle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(65))
            guard !Task.isCancelled, let self, self.isVisible, let store = self.store,
                  store.authorized, !store.stopped, !store.resizing, !store.monitor.tracking,
                  store.arrangement.plans[display.id]?.groups[groupID] == group else { return }
            let settling = store.monitor.settlingID.map(visible.contains) ?? false
            if NSEvent.pressedMouseButtons & 1 == 0, !settling {
                self.header.needsBackdrop = store.arrangement.protectHeader(groupID, on: display.id)
                if self.header.needsBackdrop {
                    if store.arrangement.fitAboveBottom(group, on: display, hidden: store.access.hiddenIDs) {
                        store.apply(display)
                        return
                    }
                    // If a member insists on a fixed top edge, use the free
                    // space above it for the buttons instead of blocking it.
                    let top = visible.compactMap { store.access.currentFrame($0)?.maxY }.max()
                    if let top, top > group.strip.minY {
                        let available = group.outer.maxY - top
                        let height = max(22, min(group.strip.height, available))
                        let y = min(top, display.usable.maxY - height)
                        self.placeTabs(CGRect(x: group.strip.minX, y: y, width: group.strip.width, height: height))
                    }
                } else {
                    self.placeTabs(group.strip)
                }
            }
            self.placeAround(numbers)
            if self.header.needsBackdrop { self.corners.orderOut(nil) }
            // An app that insists on its size can reach beyond the container.
            let inset = GroupFrame.corner + 1
            let apps = visible.compactMap(store.access.liveFrame).map { $0.insetBy(dx: inset, dy: inset) }
            for grip in self.grips where apps.contains(where: grip.frame.intersects) { grip.orderOut(nil) }
        }
    }

    private func placeAround(_ numbers: [CGWindowID]) {
        let front: CGWindowID
        let back: CGWindowID
        if numbers.count == 1 {
            front = numbers[0]
            back = numbers[0]
        } else {
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            let order = (rows as? [[String: Any]])?.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
            guard let first = order?.first(where: numbers.contains),
                  let last = order?.last(where: numbers.contains) else { orderOut(nil); return }
            front = first
            back = last
        }
        order(.below, relativeTo: Int(back))
        for panel in [corners, tabs] { panel.order(.above, relativeTo: Int(front)) }
        // The upper edge of the strip resizes the group as well.
        for grip in grips { grip.order(.above, relativeTo: tabs.windowNumber) }
    }

    private func light() {
        for case let grip as GroupGrip in grips.map(\.contentView) { grip.light() }
    }

    /// The stage has taken over. Keep all windows in place, because the one
    /// that received the mouse-down also receives the rest of the drag.
    func conceal() {
        settle?.cancel()
        for panel in [self] + layers { panel.alphaValue = 0 }
    }

    var frontNumber: Int { tabs.windowNumber }

    private func placeTabs(_ rect: CGRect) {
        if tabs.frame.size != rect.size {
            tabs.setFrame(rect, display: false)
            header.needsLayout = true
        } else if tabs.frame.origin != rect.origin {
            tabs.setFrameOrigin(rect.origin)
        }
        header.layoutSubtreeIfNeeded()
        header.displayIfNeeded()
    }

    private func place(_ group: GroupFrame, minimum: CGSize) {
        if frame.size != group.outer.size {
            setFrame(group.outer, display: false)
        } else if frame.origin != group.outer.origin {
            setFrameOrigin(group.outer.origin)
        }
        placeTabs(group.strip)
        corners.setFrame(StripCorners.area(in: group), display: false)
        joint.show(group)
        shell.configure(group, minimum: minimum)
        shell.layoutSubtreeIfNeeded()
        shell.displayIfNeeded()
        let areas = group.grips
        while grips.count < areas.count { grips.append(makeGrip()) }
        while grips.count > areas.count { grips.removeLast().orderOut(nil) }
        for (grip, area) in zip(grips, areas) where grip.frame != area {
            grip.setFrame(area, display: false)
            grip.contentView.map(grip.invalidateCursorRects)
        }
        light()
    }

    private func makeGrip() -> NSPanel {
        let panel = Self.sheet()
        // Without this the pointer would reach through what is transparent.
        panel.ignoresMouseEvents = false
        panel.contentView = GroupGrip(of: shell)
        return panel
    }

    private func addWindow() {
        guard let store else { return }
        store.selected = display
        let members = Set(store.state.group(id: groupID)?.windows ?? [])
        let menu = NSMenu()
        for window in store.items where !members.contains(window.id) {
            let entry = menu.addItem(withTitle: String(window.label.prefix(60)), action: #selector(attach(_:)), keyEquivalent: "")
            let icon = window.icon?.copy() as? NSImage
            icon?.size = CGSize(width: 16, height: 16)
            entry.image = icon
            entry.representedObject = window.id
            entry.target = self
        }
        if menu.items.isEmpty { menu.addItem(withTitle: "没有其他可用窗口", action: nil, keyEquivalent: "") }
        menu.popUp(positioning: nil, at: CGPoint(x: max(0, shell.bounds.width - 180), y: frame.height - GroupFrame.header), in: shell)
    }

    @objc private func attach(_ sender: NSMenuItem) {
        guard let store, let id = sender.representedObject as? String, store.access.currentFrame(id) != nil else { return }
        store.selected = display
        store.attachWindow(id, to: active, activate: true)
    }
}

enum Rim: CaseIterable {
    case left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight
    var left: Bool { self == .left || self == .topLeft || self == .bottomLeft }
    var right: Bool { self == .right || self == .topRight || self == .bottomRight }
    var top: Bool { self == .top || self == .topLeft || self == .topRight }
    var bottom: Bool { self == .bottom || self == .bottomLeft || self == .bottomRight }

    func resize(_ original: CGRect, by delta: CGPoint, minimum: CGSize) -> CGRect {
        let x1 = left ? min(original.maxX - minimum.width, original.minX + delta.x) : original.minX
        let y1 = bottom ? min(original.maxY - minimum.height, original.minY + delta.y) : original.minY
        let x2 = right ? max(original.minX + minimum.width, original.maxX + delta.x) : original.maxX
        let y2 = top ? max(original.minY + minimum.height, original.maxY + delta.y) : original.maxY
        return CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1)
    }

    /// Where the pointer takes hold of this edge or corner of a container.
    func area(in container: CGRect) -> CGRect {
        let all = container.insetBy(dx: -GroupFrame.reach, dy: -GroupFrame.reach)
        let corner = GroupFrame.reach + GroupFrame.radius
        let depth = (left || right) && (top || bottom) ? corner : GroupFrame.reach + GroupFrame.hold
        let width = left || right ? depth : all.width - 2 * corner
        let height = top || bottom ? depth : all.height - 2 * corner
        return CGRect(x: left ? all.minX : right ? all.maxX - width : all.minX + corner,
                      y: bottom ? all.minY : top ? all.maxY - height : all.minY + corner, width: width, height: height)
    }

    @MainActor var cursor: NSCursor {
        if #available(macOS 15, *) {
            let position: NSCursor.FrameResizePosition = switch self {
            case .left: .left
            case .right: .right
            case .top: .top
            case .bottom: .bottom
            case .topLeft: .topLeft
            case .topRight: .topRight
            case .bottomLeft: .bottomLeft
            case .bottomRight: .bottomRight
            }
            return .frameResize(position: position, directions: [.inward, .outward])
        }
        return left || right ? .resizeLeftRight : .resizeUpDown
    }
}

/// What is visible of the container itself: the strip, and what shows around
/// the upper corners of the apps and between two of them.
@MainActor
final class GroupSurface: NSView {
    let dragPacer = DragPacer()
    var resize: ((CGRect, Bool) -> Void)?
    var slide: ((CGFloat, Bool) -> Void)?
    var hold: ((Bool) -> Void)?
    var bringForward: (() -> Void)?
    var highlighted: (() -> Void)?
    /// The edge or corner the pointer can take hold of.
    fileprivate(set) var highlight: Rim? {
        didSet { if highlight != oldValue { highlighted?() } }
    }
    private var divider: CGRect?
    private var outerSize = CGSize.zero
    private var minimum = CGSize.zero
    private var drag: (origin: CGPoint, initial: CGRect, edge: Rim?, divider: CGFloat?)?
    private let floor = StripTone(radius: 28)
    private let strip = StripTone(radius: GroupFrame.radius)
    private let grip = NSView(frame: .zero)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        grip.wantsLayer = true
        grip.layer?.cornerRadius = 1.5
        for part in [floor, strip, grip] { addSubview(part) }
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("GroupSurface is created programmatically") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            grip.layer?.backgroundColor = NSColor.secondaryLabelColor.cgColor
        }
    }

    func configure(_ group: GroupFrame, minimum: CGSize) {
        self.minimum = minimum
        let local = group.divider?.offsetBy(dx: -group.outer.minX, dy: -group.outer.minY)
        guard outerSize != group.outer.size || divider != local else { return }
        outerSize = group.outer.size
        divider = local
        needsLayout = true
        window?.invalidateCursorRects(for: self)
    }

    /// The strip and as much below it as the rounded corners of an app reveal.
    static func strip(in bounds: CGRect) -> CGRect {
        bounds.divided(atDistance: GroupFrame.header + 28, from: .maxYEdge).slice
    }

    /// Only seen between two apps, or if one doesn't fill its place. It ends
    /// just inside of them. Its outline would otherwise add to theirs.
    static func floor(in bounds: CGRect) -> CGRect {
        GroupFrame.content(in: bounds).insetBy(dx: 1, dy: 1)
    }

    override func layout() {
        super.layout()
        strip.frame = Self.strip(in: bounds)
        floor.frame = Self.floor(in: bounds)
        grip.isHidden = divider == nil
        if let d = divider { grip.frame = CGRect(x: d.midX - 1.5, y: d.midY - 15, width: 3, height: 30) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        return self
    }

    fileprivate var handles: [(cursor: NSCursor, area: CGRect)] {
        Rim.allCases.map { ($0.cursor, $0.area(in: bounds)) } + (divider.map { [(.resizeLeftRight, $0)] } ?? [])
    }

    override func resetCursorRects() {
        for handle in handles { addCursorRect(handle.area, cursor: handle.cursor) }
    }

    fileprivate func edge(at point: CGPoint) -> Rim? {
        Rim.allCases.first { $0.area(in: bounds).contains(point) }
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        dragPacer.stop()
        NSApp.preventWindowOrdering()
        // The press comes from a grip or from this window itself.
        guard let frame = window?.frame,
              let place = event.window?.convertPoint(toScreen: event.locationInWindow) else { return }
        let point = CGPoint(x: place.x - frame.minX, y: place.y - frame.minY)
        let seam = divider.flatMap { $0.contains(point) ? $0.midX + frame.minX : nil }
        let edge = edge(at: point)
        if edge == nil && seam == nil { bringForward?(); return }
        drag = (NSEvent.mouseLocation, frame, edge, seam)
        hold?(true)
    }

    private func updateDrag(finished: Bool) {
        guard let drag else { return }
        let location = NSEvent.mouseLocation
        let delta = CGPoint(x: location.x - drag.origin.x, y: location.y - drag.origin.y)
        if let edge = drag.edge {
            resize?(edge.resize(drag.initial, by: delta, minimum: minimum), finished)
        } else if let seam = drag.divider {
            slide?(seam + delta.x, finished)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        dragPacer.request(in: self) { [weak self] in self?.updateDrag(finished: false) }
    }
    override func mouseUp(with event: NSEvent) {
        dragPacer.stop()
        updateDrag(finished: true)
        drag = nil
        highlight = nil
        hold?(false)
    }
}

/// Takes the pointer for the shell in a place where an app would get it.
private final class GroupGrip: NSView {
    /// The group can be dissolved while the pointer is still down.
    private weak var shell: GroupSurface?
    private let edge = EdgeLight(frame: .zero)

    init(of shell: GroupSurface) {
        self.shell = shell
        super.init(frame: .zero)
        edge.autoresizingMask = [.width, .height]
        addSubview(edge)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect,
            .mouseEnteredAndExited, .mouseMoved], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("GroupGrip is created programmatically") }

    override func resetCursorRects() {
        for handle in shell?.handles ?? [] {
            let area = handle.area.offsetBy(dx: -offset.x, dy: -offset.y)
            if area.intersects(bounds) { addCursorRect(area.intersection(bounds), cursor: handle.cursor) }
        }
    }

    /// Where this grip is in the shell.
    private var offset: CGPoint {
        guard let window, let origin = shell?.window?.frame.origin else { return .zero }
        return CGPoint(x: window.frame.minX - origin.x, y: window.frame.minY - origin.y)
    }

    func light() {
        guard let shell else { return }
        edge.show(shell.highlight, around: shell.bounds.offsetBy(dx: -offset.x, dy: -offset.y))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        shell?.highlight = shell?.edge(at: CGPoint(x: event.locationInWindow.x + offset.x,
                                                   y: event.locationInWindow.y + offset.y))
    }
    override func mouseExited(with event: NSEvent) { shell?.highlight = nil }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }
    override func mouseDown(with event: NSEvent) { shell?.mouseDown(with: event) }
    override func mouseDragged(with event: NSEvent) { shell?.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { shell?.mouseUp(with: event) }
}

/// macOS doesn't let an app in the background change the pointer. The edge or
/// corner it can take hold of lights up instead.
@MainActor
final class EdgeLight: NSView {
    private let line = CALayer()
    private let part = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        line.cornerRadius = GroupFrame.radius + 1
        line.cornerCurve = .continuous
        line.borderWidth = 3
        line.opacity = 0
        part.backgroundColor = .black
        line.mask = part
        layer?.addSublayer(line)
    }

    required init?(coder: NSCoder) { fatalError("EdgeLight is created programmatically") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ edge: Rim?, around container: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.frame = container.insetBy(dx: -1, dy: -1)
        if let edge { part.frame = edge.area(in: container).offsetBy(dx: -line.frame.minX, dy: -line.frame.minY) }
        effectiveAppearance.performAsCurrentDrawingAppearance { line.borderColor = NSColor.controlAccentColor.cgColor }
        CATransaction.commit()
        line.opacity = edge == nil ? 0 : 1
    }
}

/// The outline and the shadow of an app show beside its rounded upper corners.
/// This covers them, so that the strip and the app look like one window.
@MainActor
final class StripCorners: NSView {
    private static let reach = GroupFrame.radius + 1
    private var parts: [CALayer] = []

    static func area(in group: GroupFrame) -> CGRect {
        CGRect(x: group.outer.minX, y: group.content.maxY - reach, width: group.outer.width, height: reach)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("StripCorners is created programmatically") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        for part in parts { part.sublayers?.first?.borderColor = StripTone.color(for: effectiveAppearance) }
    }

    func show(_ group: GroupFrame) {
        let area = Self.area(in: group), reach = Self.reach
        let panes = group.pair?.compactMap { group.panes[$0] } ?? [group.content]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while parts.count > panes.count { parts.removeLast().removeFromSuperlayer() }
        while parts.count < panes.count {
            let part = CALayer(), frame = CALayer()
            part.masksToBounds = true
            frame.cornerCurve = .continuous
            frame.cornerRadius = 2 * reach
            frame.borderWidth = reach
            part.addSublayer(frame)
            layer?.addSublayer(part)
            parts.append(part)
        }
        for (part, pane) in zip(parts, panes) {
            part.frame = CGRect(x: pane.minX - area.minX, y: 0, width: pane.width, height: reach)
            // The inner edge of the border follows the corners of the app.
            part.sublayers?.first?.frame = CGRect(x: -reach, y: -4 * reach, width: pane.width + 2 * reach, height: 6 * reach)
        }
        updateColors()
        CATransaction.commit()
    }
}

/// One even tone. Glass looks the same here, since it would lie on the opaque
/// background of its own window, but costs milliseconds for each new position.
final class StripTone: NSView {
    private let radius: CGFloat

    init(radius: CGFloat) {
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("StripTone is created programmatically") }

    /// Both the live strip and its drag preview meet the app on a straight edge.
    static func roundHeader(_ layer: CALayer) {
        layer.cornerCurve = .continuous
        layer.cornerRadius = GroupFrame.radius
        layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    }

    static func color(for appearance: NSAppearance) -> CGColor {
        let tone: CGFloat = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.269 : 0.89
        return CGColor(srgbRed: tone, green: tone, blue: tone, alpha: 1)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Self.color(for: effectiveAppearance)
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
    }
}
