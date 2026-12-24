import AppKit
import MeldCore
import SwiftUI

@MainActor
final class DesktopOverlays {
    private unowned let store: MeldStore
    private var panels: [NSPanel] = []
    private(set) var groups: [UUID: GroupPanel] = [:]
    private var highlight: NSPanel?
    private var highlightStyle = ""
    private var hud: NSPanel?
    private var dismiss: Task<Void, Never>?
    init(store: MeldStore) { self.store = store }

    private func panel(_ frame: NSRect, interactive: Bool) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.ignoresMouseEvents = !interactive
        panel.collectionBehavior = [.transient, .ignoresCycle]
        return panel
    }

    func hide() {
        groups.values.forEach { $0.orderOut(nil) }
        groups.removeAll()
        panels.forEach { $0.orderOut(nil) }
        panels = []
        hidePreview()
        hud?.orderOut(nil)
        hud = nil
    }

    func follow(on display: Display) {
        guard let plan = store.arrangement.plans[display.id] else { return }
        for (id, group) in plan.groups {
            groups[id]?.follow(group, minimum: store.minimum(for: group))
        }
        if store.groupDrag != nil { panels.forEach { $0.orderOut(nil) } }
    }

    func sync() {
        guard !store.resizing else { return }
        panels.forEach { $0.orderOut(nil) }
        panels = []
        guard store.authorized, !store.stopped else { hide(); return }
        var keep = Set<UUID>()
        for display in store.displays {
            guard let plan = store.arrangement.plans[display.id] else { continue }
            for tile in plan.layout.tiles {
                guard let group = plan.groups[tile.id] else { continue }
                keep.insert(tile.id)
                let shell = groups[tile.id] ?? GroupPanel(frame: group.outer)
                shell.sync(group, tile: tile, on: display, store: store)
                groups[tile.id] = shell
            }
        }
        for id in Set(groups.keys).subtracting(keep) { groups.removeValue(forKey: id)?.orderOut(nil) }
        guard
              let front = store.access.focusedID(),
              store.arrangement.plans.values.contains(where: { $0.active.contains(front) }) else { return }
        for display in store.displays {
            guard let plan = store.arrangement.plans[display.id] else { continue }
            let blocked = store.windows.filter { $0.onScreen && plan.targets[$0.id] == nil }
            func uncovered(_ rect: CGRect) -> Bool {
                !blocked.contains { $0.frame.intersects(rect) && $0.pid == store.window(front)?.pid }
            }
            for seam in plan.layout.seams where seam.frame.width > 2 && seam.frame.height > 2 && uncovered(seam.frame) {
                let handle = SeamView(frame: CGRect(origin: .zero, size: seam.frame.size))
                handle.vertical = seam.vertical
                handle.changed = { [weak store] point, finished in
                    let rect = seam.bounds
                    let ratio = seam.vertical ? (point.x - rect.minX) / rect.width : (point.y - rect.minY) / rect.height
                    store?.selected = display.id
                    store?.resize(seam.id, ratio: ratio, finished: finished)
                }
                let p = panel(seam.frame, interactive: true)
                p.contentView = handle
                p.orderFrontRegardless()
                panels.append(p)
            }
        }
    }

    func preview(_ frame: CGRect, tabs: Bool, framing: Bool = false) {
        guard frame.width > 8, frame.height > 8 else { return }
        let label = framing ? "框选聚焦" : (tabs ? "合并为标签" : "停靠窗口")
        if let highlight, highlightStyle == label {
            if highlight.frame != frame { highlight.setFrame(frame, display: true) }
            return
        }
        highlightStyle = label
        let p = highlight ?? panel(frame, interactive: false)
        p.setFrame(frame, display: false)
        p.contentView = NSHostingView(rootView:
            RoundedRectangle(cornerRadius: 13).fill(Color.indigo.opacity(0.24))
                .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.9), lineWidth: 2) }
                .overlay {
                    Label(label, systemImage: framing ? "viewfinder" : (tabs ? "square.on.square" : "rectangle.split.2x1"))
                        .font(.headline).padding(.horizontal, 18).padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                }
        )
        p.orderFrontRegardless()
        highlight = p
    }

    func hidePreview() { highlight?.orderOut(nil); highlight = nil }

    func flash(_ text: String, on display: Display) {
        hud?.orderOut(nil)
        dismiss?.cancel()
        let p = panel(CGRect(x: display.usable.midX - 175, y: display.usable.minY + 42,
                             width: 350, height: 58), interactive: false)
        p.contentView = NSHostingView(rootView:
            Label(text, systemImage: "rectangle.split.2x1").font(.headline)
                .padding(.horizontal, 20).padding(.vertical, 12).background(.regularMaterial, in: Capsule())
                .frame(width: 350, height: 58))
        p.orderFrontRegardless()
        hud = p
        dismiss = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            if !Task.isCancelled { self?.hud?.orderOut(nil); self?.hud = nil }
        }
    }
}

private final class SeamView: NSView {
    var vertical = false
    var changed: ((CGPoint, Bool) -> Void)?
    private var last = 0.0
    private var hovering = false { didSet { needsDisplay = true } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.01).setFill()
        bounds.fill()
        guard hovering else { return }
        NSColor.white.withAlphaComponent(0.65).setFill()
        let w = vertical ? 3 : min(32, bounds.width)
        let h = vertical ? min(32, bounds.height) : 3
        NSBezierPath(roundedRect: CGRect(x: bounds.midX-w/2, y: bounds.midY-h/2, width: w, height: h),
                     xRadius: 1.5, yRadius: 1.5).fill()
    }
    override func mouseDragged(with event: NSEvent) {
        guard event.timestamp - last > 0.045 else { return }
        last = event.timestamp
        changed?(NSEvent.mouseLocation, false)
    }
    override func mouseUp(with event: NSEvent) { changed?(NSEvent.mouseLocation, true) }
}
