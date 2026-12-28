import AppKit
import MeldCore
import SwiftUI

@MainActor
final class DesktopOverlays {
    private unowned let store: MeldStore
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
        hidePreview()
        hud?.orderOut(nil)
        hud = nil
    }

    /// The pointer is down on a handle that changes these groups.
    func prepare(_ ids: Set<UUID>, on display: Display) {
        // The mouse-up of the last drag got lost.
        if let stage, stage.lifted { store.finishDrag(on: stage.display) }
        stage?.remove()
        stage = nil
        guard store.authorized, let plan = store.arrangement.plans[display.id] else { return }
        stage = makeStage(on: display, from: plan)
        stage?.prepare(ids)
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
    }

    func sync() {
        guard !store.resizing else { return }
        defer { land() }
        guard store.authorized, !store.stopped else { hide(); return }
        var keep = Set<UUID>()
        for display in store.displays {
            guard let plan = store.arrangement.plans[display.id] else { continue }
            for item in plan.projected {
                guard let group = plan.groups[item.id] else { continue }
                keep.insert(item.id)
                let shell = groups[item.id] ?? GroupPanel(frame: group.outer)
                shell.sync(group, item: item, on: display, store: store)
                groups[item.id] = shell
            }
        }
        for id in Set(groups.keys).subtracting(keep) { groups.removeValue(forKey: id)?.orderOut(nil) }
    }

    /// The layout may have changed, so a stage that was only prepared is stale.
    private func land() {
        guard let stage else { return }
        if stage.lifted { stage.land(on: store.arrangement.plans[stage.display.id]) } else { stage.remove() }
        self.stage = nil
    }

    func preview(_ frame: CGRect, joining: Bool) {
        guard frame.width > 8, frame.height > 8 else { return }
        let label = joining ? "加入窗口组" : "合并为窗口组"
        if let highlight, highlightStyle == label {
            if highlight.frame != frame { highlight.setFrame(frame, display: true) }
            return
        }
        highlightStyle = label
        let p = highlight ?? panel(frame, interactive: false)
        p.setFrame(frame, display: false)
        p.contentView = NSHostingView(rootView:
            RoundedRectangle(cornerRadius: 13).fill(Color.indigo.opacity(0.24))
                .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.indigo.opacity(0.9), lineWidth: 2) }
                .overlay {
                    Label(label, systemImage: "square.on.square")
                        .font(.headline).padding(.horizontal, 18).padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                }
        )
        p.orderFrontRegardless()
        highlight = p
    }

    func hidePreview() { highlight?.orderOut(nil); highlight = nil }

    func showPendingDrop(in pane: CGRect) {
        guard highlight == nil else { return }
        let frame = CGRect(x: pane.midX - 92, y: pane.maxY - 66, width: 184, height: 46)
        let p = panel(frame, interactive: false)
        p.animationBehavior = .none
        p.contentView = NSHostingView(rootView:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在合并窗口…")
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule()))
        p.orderFrontRegardless()
        highlight = p
    }

    func flash(_ text: String, on display: Display) {
        hud?.orderOut(nil)
        dismiss?.cancel()
        let p = panel(CGRect(x: display.usable.midX - 175, y: display.usable.minY + 42,
                             width: 350, height: 58), interactive: false)
        p.contentView = NSHostingView(rootView:
            Label(text, systemImage: "square.on.square").font(.headline)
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
