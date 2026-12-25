import AppKit
import MeldCore
import SwiftUI

@MainActor
final class DesktopOverlays {
    private unowned let store: MeldStore
    private var panels: [NSPanel] = []
    private(set) var groups: [UUID: GroupPanel] = [:]
    private(set) var stage: DragStage?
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
        stage?.remove()
        stage = nil
        groups.values.forEach { $0.orderOut(nil) }
        groups.removeAll()
        panels.forEach { $0.orderOut(nil) }
        panels = []
        hidePreview()
        hud?.orderOut(nil)
        hud = nil
    }

    /// The pointer is down on a handle that changes these tiles.
    func prepare(_ tiles: Set<UUID>, on display: Display) {
        // The mouse-up of the last drag got lost.
        if let stage, stage.lifted { store.finishDrag(on: stage.display) }
        stage?.remove()
        stage = nil
        guard store.authorized, let plan = store.arrangement.plans[display.id] else { return }
        stage = makeStage(on: display, from: plan)
        stage?.prepare(tiles)
    }

    /// It was a click after all.
    func discard() {
        guard let stage, !stage.lifted else { return }
        stage.remove()
        self.stage = nil
    }

    private func makeStage(on display: Display, from plan: Plan) -> DragStage {
        DragStage(panel: panel(display.frame, interactive: false), display: display, plan: plan, store: store)
    }

    func follow(on display: Display, from base: Plan, following: String?) {
        guard let plan = store.arrangement.plans[display.id] else { return }
        if stage?.display != display { stage?.remove(); stage = nil }
        let stage = stage ?? makeStage(on: display, from: base)
        self.stage = stage
        stage.follow(plan, following: following)
    }

    func conceal(_ ids: Set<UUID>) {
        for id in ids { groups[id]?.conceal() }
        // A divider keeps receiving the drag that started on it.
        panels.forEach { $0.alphaValue = 0 }
    }

    func sync() {
        guard !store.resizing else { return }
        defer { land() }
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
                let sides = Set(plan.layout.tiles.filter { seam.bounds.intersects($0.frame) }.map(\.id))
                handle.pressed = { [weak self] in self?.prepare(sides, on: display) }
                let p = panel(seam.frame, interactive: true)
                p.contentView = handle
                p.orderFrontRegardless()
                panels.append(p)
            }
        }
    }

    /// The layout may have changed, so a stage that was only prepared is stale.
    private func land() {
        guard let stage else { return }
        if stage.lifted { stage.land(on: store.arrangement.plans[stage.display.id]) } else { stage.remove() }
        self.stage = nil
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
    var pressed: (() -> Void)?
    var changed: ((CGPoint, Bool) -> Void)?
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
    override func mouseDown(with event: NSEvent) { pressed?() }
    override func mouseDragged(with event: NSEvent) {
        changed?(NSEvent.mouseLocation, false)
    }
    override func mouseUp(with event: NSEvent) { changed?(NSEvent.mouseLocation, true) }
}
