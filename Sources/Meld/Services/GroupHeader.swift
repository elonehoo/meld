import AppKit

/// Transparent title bar of a nonactivating group panel. Only the host moves
/// the frame, so all members can follow the same screen-space displacement.
@MainActor
final class GroupHeader: NSView, NSViewToolTipOwner {
    var select: ((String) -> Void)?
    var detach: ((String) -> Void)?
    var toggleSplit: (() -> Void)?
    var zoom: (() -> Void)?
    var fit: (() -> Void)?
    var add: (() -> Void)?
    var move: ((CGPoint, Bool) -> Void)?
    /// The handle is held, which may become a drag, or was let go without one.
    var hold: ((Bool) -> Void)?

    fileprivate enum Part: Hashable {
        case grip, tab(String), plus, split, zoom, more
    }

    private var items: [ManagedWindow] = []
    private var icons: [String: NSImage] = [:]
    private var active = ""
    private var pair: [String] = []
    private var enlarged = false
    fileprivate var cells: [(part: Part, rect: CGRect)] = []
    private var hover: Part?
    private var pressed: Part?
    private var origin = CGPoint.zero
    private var dragging = false
    private var tearing = false
    let dragPacer = DragPacer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("窗口组")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect,
            .mouseEnteredAndExited, .mouseMoved], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("GroupHeader is created programmatically") }

    fileprivate convenience init(copying other: GroupHeader) {
        self.init(frame: other.frame)
        (items, icons, active, pair, enlarged) = (other.items, other.icons, other.active, other.pair, other.enlarged)
        (hover, pressed) = (other.hover, other.pressed)
    }

    func update(items: [ManagedWindow], active: String, pair: [String]?, enlarged: Bool) {
        let pair = pair ?? []
        guard self.active != active || self.pair != pair || self.enlarged != enlarged ||
                !self.items.elementsEqual(items, by: { $0.id == $1.id && $0.label == $1.label }) else { return }
        self.items = items
        self.active = active
        self.pair = pair
        self.enlarged = enlarged
        let bundles = Set(items.map(\.bundleID))
        icons = icons.filter { bundles.contains($0.key) }
        for item in items where icons[item.bundleID] == nil { icons[item.bundleID] = item.icon }
        needsLayout = true
        needsDisplay = true
    }

    private var bar: CGRect { bounds }
    var needsBackdrop = false {
        didSet { if oldValue != needsBackdrop { needsDisplay = true } }
    }

    fileprivate func arrange() {
        cells.removeAll(keepingCapacity: true)
        let controls: [Part] = [.plus, .split, .zoom, .more]
        let start = bar.width - CGFloat(controls.count) * 27 - 8
        let available = max(0, start - 26 - 16)
        // Keep both side-by-side members reachable even at the minimum width.
        let count = min(items.count, max(2, Int(available / 46)))
        var visible = Set([active] + pair)
        for item in items where visible.count < count { visible.insert(item.id) }
        let shown = items.filter { visible.contains($0.id) }
        let width = min(190, floor(available / CGFloat(max(1, shown.count))))
        for (i, item) in shown.enumerated() {
            cells.append((.tab(item.id), CGRect(x: 26 + CGFloat(i) * width, y: bar.midY - 12,
                                                 width: max(0, width - 2), height: 24)))
        }
        for (i, control) in controls.enumerated() {
            cells.append((control, CGRect(x: start + CGFloat(i) * 27, y: bar.midY - 12, width: 26, height: 24)))
        }
    }

    override func layout() {
        super.layout()
        arrange()
        removeAllToolTips()
        for rect in dragAreas { addToolTip(rect, owner: self, userData: nil) }
        for cell in cells { addToolTip(cell.rect, owner: self, userData: nil) }
        setAccessibilityChildren(cells.map { cell -> GroupAction in
            let action = GroupAction()
            action.setAccessibilityRole(.button)
            action.setAccessibilityParent(self)
            action.setAccessibilityLabel(label(cell.part))
            action.setAccessibilityFrameInParentSpace(cell.rect)
            action.setAccessibilitySelected(cell.part == .tab(active))
            action.perform = { [weak self] in self?.invoke(cell.part) }
            return action
        })
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bar.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    private func part(at point: CGPoint) -> Part {
        cells.first { $0.rect.contains(point) }?.part ?? .grip
    }

    private var dragAreas: [CGRect] {
        let leftEdge = cells.first?.rect.minX ?? 26
        let tabEnd = cells.last(where: {
            if case .tab = $0.part { return true }
            return false
        })?.rect.maxX ?? leftEdge
        let toolsStart = cells.first { $0.part == .plus }?.rect.minX ?? bar.maxX
        return [CGRect(x: 0, y: 0, width: leftEdge, height: bar.height),
                CGRect(x: tabEnd, y: 0, width: max(0, toolsStart - tabEnd), height: bar.height)]
    }

    private func label(_ part: Part) -> String {
        switch part {
        case .grip: return "拖动窗口组，双击放大或还原"
        case .tab(let id): return items.first { $0.id == id }?.label ?? "标签"
        case .plus: return "添加窗口…"
        case .split: return pair.isEmpty ? "并排显示" : "结束并排"
        case .zoom: return enlarged ? "还原窗口组" : "放大窗口组"
        case .more: return "全部标签与窗口组操作"
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
              userData: UnsafeMutableRawPointer?) -> String {
        let part = part(at: point)
        if case .tab = part { return label(part) + "\n单击切换，拖出标签栏可移出窗口" }
        return label(part)
    }

    override func draw(_ dirtyRect: NSRect) {
        // An app casts its shadow on the strip and has a line around it. Cover
        // both, so that the two look like one window, and the app as well if
        // it refuses to leave the strip.
        let tone = NSColor(cgColor: StripTone.color(for: effectiveAppearance)) ?? .windowBackgroundColor
        tone.setFill()
        if needsBackdrop {
            bounds.fill()
        } else {
            CGRect(x: 0, y: 0, width: bounds.width, height: min(StripTone.shaded, bounds.height)).fill()
            // Keep the rest hit-testable, including the space used to drag.
            tone.withAlphaComponent(0.025).setFill()
            CGRect(x: 0, y: StripTone.shaded, width: bounds.width, height: max(0, bounds.height - StripTone.shaded)).fill()
        }
        draw(.grip, in: CGRect(x: 0, y: bar.midY - 12, width: 26, height: 24))
        for cell in cells { draw(cell.part, in: cell.rect) }
    }

    fileprivate func draw(_ part: Part, in rect: CGRect) {
        if part == .grip {
            NSColor.secondaryLabelColor.withAlphaComponent(hover == .grip ? 0.8 : 0.48).setFill()
            for x: CGFloat in [11, 15] {
                for y: CGFloat in [-4, 0, 4] {
                    NSBezierPath(ovalIn: CGRect(x: rect.minX + x, y: rect.midY + y - 1, width: 2, height: 2)).fill()
                }
            }
            return
        }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let shape = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        let selected = part == .tab(active) || (part == .split && !pair.isEmpty)
        if selected {
            NSColor.white.withAlphaComponent(dark ? 0.16 : 0.8).setFill()
            shape.fill()
            NSColor.labelColor.withAlphaComponent(0.09).setStroke()
            shape.lineWidth = 0.6
            shape.stroke()
        }
        if pressed == part || hover == part {
            NSColor.labelColor.withAlphaComponent(pressed == part ? 0.12 : 0.065).setFill()
            shape.fill()
        }
        if case let .tab(id) = part, let item = items.first(where: { $0.id == id }) {
            drawTab(item, in: rect, selected: selected)
            return
        }
        let name: String
        switch part {
        case .plus: name = "plus"
        case .split: name = pair.isEmpty ? "rectangle.split.2x1" : "rectangle.split.2x1.fill"
        case .zoom: name = enlarged ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        default: name = "ellipsis"
        }
        let tint: NSColor = selected ? .controlAccentColor : .labelColor.withAlphaComponent(0.82)
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            .applying(.init(paletteColors: [tint]))
        if let icon = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            icon.draw(at: CGPoint(x: rect.midX - icon.size.width / 2, y: rect.midY - icon.size.height / 2),
                      from: .zero, operation: .sourceOver, fraction: 1)
        }
    }

    private func drawTab(_ item: ManagedWindow, in rect: NSRect, selected: Bool) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let duplicates = items.filter { $0.bundleID == item.bundleID }
        let suffix = duplicates.count > 1 ? " \((duplicates.firstIndex { $0.id == item.id } ?? 0) + 1)" : ""
        let title = (item.appName + suffix) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: selected ? .semibold : .regular),
            .foregroundColor: selected ? NSColor.labelColor : NSColor.labelColor.withAlphaComponent(0.8),
            .paragraphStyle: style
        ]
        let measured = title.size(withAttributes: attributes)
        let width = rect.width < 58 ? 0 : min(rect.width - 34, ceil(measured.width))
        let x = round(rect.midX - (width == 0 ? 9 : (width + 22) / 2))
        let icon = icons[item.bundleID] ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        icon?.draw(in: CGRect(x: x, y: rect.midY - 9, width: 18, height: 18))
        if width > 0 {
            title.draw(in: CGRect(x: x + 22, y: floor(rect.midY - measured.height / 2),
                                  width: width, height: ceil(measured.height)), withAttributes: attributes)
        }
        if let side = pair.firstIndex(of: item.id) {
            NSColor.controlAccentColor.setFill()
            let x = side == 0 ? rect.minX + 2 : rect.maxX - 4
            NSBezierPath(roundedRect: CGRect(x: x, y: rect.midY - 5, width: 2, height: 10),
                         xRadius: 1, yRadius: 1).fill()
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        for rect in dragAreas { addCursorRect(rect, cursor: .openHand) }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        let part = part(at: convert(event.locationInWindow, from: nil))
        if hover != part { hover = part; needsDisplay = true }
    }
    override func mouseExited(with event: NSEvent) { hover = nil; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        dragPacer.stop()
        NSApp.preventWindowOrdering()
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        pressed = part(at: convert(event.locationInWindow, from: nil))
        origin = NSEvent.mouseLocation
        dragging = false
        tearing = false
        needsDisplay = true
        if pressed == .grip { hold?(true) }
    }

    private var delta: CGPoint {
        let point = NSEvent.mouseLocation
        return CGPoint(x: point.x - origin.x, y: point.y - origin.y)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        let offset = delta
        guard dragging || hypot(offset.x, offset.y) > 4 else { return }
        if pressed == .grip {
            dragging = true
            NSCursor.closedHand.set()
            dragPacer.request(in: self) { [weak self] in
                guard let self else { return }
                self.move?(self.delta, false)
            }
        } else if case .tab = pressed {
            dragging = true
            tearing = !bounds.insetBy(dx: -10, dy: -12).contains(convert(event.locationInWindow, from: nil))
            (tearing ? NSCursor.disappearingItem : .closedHand).set()
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragPacer.stop()
        guard let part = pressed else { return }
        pressed = nil
        needsDisplay = true
        defer { if part == .grip { hold?(false) } }
        let point = convert(event.locationInWindow, from: nil)
        if dragging {
            NSCursor.arrow.set()
            if part == .grip { move?(delta, true); return }
            if case let .tab(id) = part, tearing, !bounds.contains(point) { detach?(id); return }
        }
        guard self.part(at: point) == part else { return }
        if event.clickCount == 2 {
            switch part {
            case .grip, .tab: zoom?(); return
            default: break
            }
        }
        invoke(part)
    }

    private func invoke(_ part: Part) {
        switch part {
        case .tab(let id): select?(id)
        case .plus: add?()
        case .split: toggleSplit?()
        case .zoom: zoom?()
        case .more: actions(for: active).popUp(positioning: nil, at: NSPoint(x: bounds.maxX - 35, y: 0), in: self)
        case .grip: select?(active)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        NSApp.preventWindowOrdering()
        let target = part(at: convert(event.locationInWindow, from: nil))
        var id = active
        if case let .tab(tab) = target { id = tab }
        NSMenu.popUpContextMenu(actions(for: id), with: event, for: self)
    }

    private func actions(for id: String) -> NSMenu {
        let menu = NSMenu()
        func entry(_ title: String, _ selector: Selector, id: String? = nil) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
            item.representedObject = id
            item.target = self
            return item
        }
        _ = entry(label(.plus), #selector(addWindow))
        _ = entry(label(.split), #selector(splitWindows))
        _ = entry(label(.zoom), #selector(zoomWindows))
        _ = entry("放回平铺", #selector(fitWindows))
        if let app = items.first(where: { $0.id == id }) {
            _ = entry("移出「\(app.appName.prefix(22))」", #selector(removeWindow), id: id)
        }
        menu.addItem(.separator())
        for item in items {
            let row = entry(String(item.label.prefix(30)), #selector(pick), id: item.id)
            let icon = icons[item.bundleID]?.copy() as? NSImage
            icon?.size = NSSize(width: 16, height: 16)
            row.image = icon
            row.state = item.id == active ? .on : .off
        }
        return menu
    }

    @objc private func pick(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { select?(id) }
    }
    @objc private func removeWindow(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { detach?(id) }
    }
    @objc private func addWindow() { add?() }
    @objc private func splitWindows() { toggleSplit?() }
    @objc private func zoomWindows() { zoom?() }
    @objc private func fitWindows() { fit?() }
}

/// A copy of the strip for the drag stage, with its current highlight. Drawing
/// it takes several milliseconds, and AppKit would draw a view again for each
/// new position. These are pictures of the parts which only ever move.
@MainActor
final class StillHeader: NSView {
    private let source: GroupHeader
    private let cover = CALayer()
    private var parts: [GroupHeader.Part: CALayer] = [:]

    init(copying header: GroupHeader) {
        source = GroupHeader(copying: header)
        super.init(frame: header.frame)
        wantsLayer = true
        layer?.addSublayer(cover)
    }

    required init?(coder: NSCoder) { fatalError("StillHeader is created programmatically") }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        redraw()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    private func redraw() {
        for part in parts.values { part.contents = nil }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        source.setFrameSize(bounds.size)
        source.arrange()
        let cells = [(part: GroupHeader.Part.grip, rect: CGRect(x: 0, y: bounds.midY - 12, width: 26, height: 24))] + source.cells
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cover.backgroundColor = StripTone.color(for: effectiveAppearance)
        cover.frame = CGRect(x: 0, y: 0, width: bounds.width, height: StripTone.shaded)
        for (part, layer) in parts where !cells.contains(where: { $0.part == part }) {
            layer.removeFromSuperlayer()
            parts[part] = nil
        }
        for (part, rect) in cells {
            let picture = parts[part] ?? CALayer()
            if parts[part] == nil {
                parts[part] = picture
                layer?.addSublayer(picture)
            }
            // Leave room for the outline around the selected tab.
            let frame = rect.insetBy(dx: -1, dy: -1)
            if picture.contents == nil || picture.bounds.size != frame.size { picture.contents = image(of: part, size: frame.size) }
            picture.frame = frame
        }
        CATransaction.commit()
    }

    private func image(of part: GroupHeader.Part, size: CGSize) -> CGImage? {
        let scale = window?.backingScaleFactor ?? 2
        guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            source.draw(part, in: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1))
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}

@MainActor
private final class GroupAction: NSAccessibilityElement {
    var perform: (() -> Void)?
    override func accessibilityPerformPress() -> Bool {
        perform?()
        return true
    }
}
