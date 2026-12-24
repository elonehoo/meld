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
    private let tabs = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                               backing: .buffered, defer: false)
    private weak var store: MeldStore?
    private var display = ""
    private var active = ""
    private var groupID = UUID()
    private var settle: Task<Void, Never>?
    private var lastGeometry: GroupFrame?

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
        tabs.level = .normal
        tabs.isFloatingPanel = false
        tabs.hidesOnDeactivate = false
        tabs.isReleasedWhenClosed = false
        tabs.isOpaque = false
        tabs.backgroundColor = .clear
        tabs.isMovable = false
        tabs.hasShadow = false
        tabs.title = "Meld · 标签栏"
        tabs.acceptsMouseMovedEvents = true
        tabs.collectionBehavior = [.transient, .ignoresCycle]
        tabs.contentView = header
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func orderOut(_ sender: Any?) {
        settle?.cancel()
        shell.dragPacer.stop()
        header.dragPacer.stop()
        tabs.orderOut(sender)
        super.orderOut(sender)
    }

    func sync(_ group: GroupFrame, tile: LayoutTile, on display: Display, store: MeldStore) {
        self.store = store
        self.active = tile.active
        self.display = display.id
        self.groupID = tile.id
        let groupID = tile.id
        let items = tile.windows.compactMap(store.window)
        let bounds = display.usable.insetBy(dx: store.options.gap, dy: store.options.gap)
        let zoom = store.desktops[display.id]?.space.state.zoom == tile.id || group.outer == bounds
        header.update(items: items, active: tile.active, pair: group.pair, enlarged: zoom)
        header.select = { [weak store] id in
            store?.selected = display.id
            store?.select(id, activate: true)
        }
        header.detach = { [weak store] id in
            store?.selected = display.id
            store?.detach(id, activate: true)
        }
        header.toggleSplit = { [weak store] in
            store?.selected = display.id
            store?.toggleSplit(groupID)
        }
        header.zoom = { [weak store] in
            store?.selected = display.id
            store?.focus(tile.active, activate: true)
        }
        header.fit = { [weak store] in
            store?.selected = display.id
            store?.fitGroup(groupID)
        }
        header.add = { [weak self] in self?.addWindow() }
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
            store?.select(tile.active, activate: true)
        }
        follow(group, minimum: store.minimum(for: group))
        let visible = group.pair ?? [tile.active]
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
            if NSEvent.pressedMouseButtons & 1 == 0 {
                self.header.needsBackdrop = store.arrangement.protectHeader(groupID, on: display.id)
                if self.header.needsBackdrop {
                    if store.arrangement.fitAboveBottom(group, on: display) {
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
        tabs.order(.above, relativeTo: Int(front))
    }

    private func placeTabs(_ rect: CGRect, live: Bool = false) {
        if tabs.frame.size != rect.size {
            tabs.setFrame(rect, display: false)
            header.needsLayout = true
        } else if tabs.frame.origin != rect.origin {
            tabs.setFrameOrigin(rect.origin)
        }
        guard !live else { return }
        header.layoutSubtreeIfNeeded()
        header.displayIfNeeded()
    }

    func follow(_ group: GroupFrame, minimum: CGSize, live: Bool = false) {
        if live && lastGeometry == group { return }
        lastGeometry = group
        let resized = frame.size != group.outer.size
        if resized {
            setFrame(group.outer, display: false)
        } else if frame.origin != group.outer.origin {
            setFrameOrigin(group.outer.origin)
        }
        var bar = group.strip
        if live && header.needsBackdrop {
            bar.size.height = tabs.frame.height
            bar.origin.y = group.outer.maxY - bar.height
        }
        placeTabs(bar, live: live)
        shell.configure(group, minimum: minimum)
        guard !live else { return }
        shell.layoutSubtreeIfNeeded()
        shell.displayIfNeeded()
    }

    private func addWindow() {
        guard let store else { return }
        store.selected = display
        let members = Set(store.state.layout.windows(in: groupID))
        let menu = NSMenu()
        for window in store.items where !members.contains(window.id) {
            let entry = menu.addItem(withTitle: String(window.label.prefix(60)), action: #selector(attach(_:)), keyEquivalent: "")
            let icon = NSRunningApplication(processIdentifier: window.pid)?.icon?.copy() as? NSImage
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
        store.dock(id, edge: .center, target: active, activate: true)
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

@MainActor
final class GroupSurface: NSView {
    let dragPacer = DragPacer()
    var resize: ((CGRect, Bool) -> Void)?
    var slide: ((CGFloat, Bool) -> Void)?
    var bringForward: (() -> Void)?
    private var divider: CGRect?
    private var outerSize = CGSize.zero
    private var minimum = CGSize.zero
    private var drag: (origin: CGPoint, initial: CGRect, edge: Rim?, divider: CGFloat?)?
    private let material: NSView
    private let well = NSView(frame: .zero)
    private let grip = NSView(frame: .zero)

    override init(frame: NSRect) {
        if #available(macOS 26, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let glass = NSGlassEffectView(frame: frame)
            glass.style = .regular
            glass.cornerRadius = 17
            glass.contentView = NSView()
            material = glass
        } else {
            let surface = NSVisualEffectView(frame: frame)
            surface.material = .popover
            surface.blendingMode = .behindWindow
            surface.state = .active
            material = surface
        }
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 17
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.7
        addSubview(material)
        well.wantsLayer = true
        well.layer?.cornerRadius = 12
        well.layer?.cornerCurve = .continuous
        addSubview(well)
        grip.wantsLayer = true
        grip.layer?.cornerRadius = 1.5
        addSubview(grip)
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("GroupSurface is created programmatically") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
            well.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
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

    override func layout() {
        super.layout()
        // The native application windows cover the interior. Limit the
        // backdrop filter to the visible title region and its corner radius.
        let band = min(bounds.height, GroupFrame.header + 17)
        material.frame = CGRect(x: 0, y: bounds.maxY - band, width: bounds.width, height: band)
        well.frame = GroupFrame.content(in: bounds)
        grip.isHidden = divider == nil
        if let d = divider { grip.frame = CGRect(x: d.midX - 1.5, y: d.midY - 15, width: 3, height: 30) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        return self
    }

    private var zones: [(Rim, CGRect)] {
        let w = bounds.width, h = bounds.height, k: CGFloat = 17, d = GroupFrame.rim
        return [
            (.topLeft, CGRect(x: 0, y: h - k, width: k, height: k)),
            (.topRight, CGRect(x: w - k, y: h - k, width: k, height: k)),
            (.bottomLeft, CGRect(x: 0, y: 0, width: k, height: k)),
            (.bottomRight, CGRect(x: w - k, y: 0, width: k, height: k)),
            (.left, CGRect(x: 0, y: k, width: d, height: h - 2*k)),
            (.right, CGRect(x: w - d, y: k, width: d, height: h - 2*k)),
            (.top, CGRect(x: k, y: h - 4, width: w - 2*k, height: 4)),
            (.bottom, CGRect(x: k, y: 0, width: w - 2*k, height: d))
        ]
    }

    override func resetCursorRects() {
        for (edge, rect) in zones { addCursorRect(rect, cursor: edge.cursor) }
        if let divider { addCursorRect(divider, cursor: .resizeLeftRight) }
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        dragPacer.stop()
        NSApp.preventWindowOrdering()
        guard let frame = window?.frame else { return }
        let point = convert(event.locationInWindow, from: nil)
        let seam = divider.flatMap { $0.contains(point) ? $0.midX + frame.minX : nil }
        let edge = zones.first { $0.1.contains(point) }?.0
        if edge == nil && seam == nil { bringForward?(); return }
        drag = (NSEvent.mouseLocation, frame, edge, seam)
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
    }
}
