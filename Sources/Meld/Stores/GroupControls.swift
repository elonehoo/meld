import AppKit
import MeldCore

struct GroupDrag {
    let plan: Plan
    let state: ViewState
    var last: ViewState?
    var recorded = false
}

struct GroupMagnification {
    let display: String
    let tile: UUID?
    let origin: CGRect
    let pointer: CGPoint
    var amount: CGFloat = 0
    var stepped = false
}

extension MeldStore {
    var canvas: CGRect { screen.usable.insetBy(dx: options.gap, dy: options.gap) }

    func preferredFrame(_ id: String) -> CGRect? {
        guard authorized, let rect = access.currentFrame(id) ?? window(id)?.frame else { return nil }
        return GroupFrame.fit(GroupFrame.enclosing(rect), inside: canvas)
    }

    func fitGroup(_ id: UUID) {
        desktop.space.change { view in
            view.zoom = nil
            view.selection = nil
            view.editGroup(id) { $0.frame = nil }
        }
        commit(force: true)
    }

    func reorderTab(_ id: String, to target: String) {
        guard id != target, let node = state.layout.node(for: id),
              state.layout.node(for: target) == node else { return }
        let before = state
        desktop.space.change { view in
            view.layout.moveTab(id, to: target)
            let tabs = view.layout.windows(in: node)
            view.editGroup(node) { group in
                if let pair = group.pair, pair.count == 2 {
                    let ordered = tabs.filter(pair.contains)
                    if ordered.count == 2 { group.pair = ordered }
                }
            }
        }
        guard state != before else { return }
        commit()
    }

    func toggleSplit(_ id: UUID) {
        guard let tile = state.project(in: canvas, hidden: hidden, gap: options.gap).tiles.first(where: { $0.id == id }),
              let neighbor = tile.windows.first(where: { $0 != tile.active }) else { return }
        let split = state.groups?[id]?.split == nil
        let area = canvas
        let enlarged = state.zoom != nil
        desktop.space.change { view in
            view.editGroup(id) { group in
                group.pair = split ? tile.windows.filter { $0 == tile.active || $0 == neighbor } : nil
                group.split = split ? 0.5 : nil
                // Give a narrow, undocked group room for two usable panes.
                if split, !enlarged, tile.frame.width < min(area.width, 840) {
                    let w = min(area.width, max(840, tile.frame.width * 1.6))
                    let frame = tile.frame.insetBy(dx: (tile.frame.width - w) / 2, dy: 0)
                    group.place(GroupFrame.fit(frame, inside: area), in: area)
                }
            }
        }
        commit(activate: controlVisible ? nil : tile.active, force: true)
    }

    func minimum(for group: GroupFrame) -> CGSize {
        let height = group.panes.keys.compactMap { minimumSizes[$0]?.height }.max() ?? 0
        let width: CGFloat
        if let pair = group.pair {
            let left = max(150, minimumSizes[pair[0]]?.width ?? 0)
            let right = max(150, group.panes.keys.filter { $0 != pair[0] }.compactMap { minimumSizes[$0]?.width }.max() ?? 0)
            width = left + right + GroupFrame.gutter
        } else {
            width = group.panes.keys.compactMap { minimumSizes[$0]?.width }.max() ?? 0
        }
        return CGSize(width: max(300, width), height: max(170, height + GroupFrame.header))
    }

    func splitRatio(for group: GroupFrame, width: CGFloat, desired: CGFloat) -> CGFloat {
        guard let pair = group.pair else { return 0.5 }
        let length = max(1, width - GroupFrame.gutter)
        let left = max(125, minimumSizes[pair[0]]?.width ?? 0) / length
        let right = max(125, group.panes.keys.filter { $0 != pair[0] }.compactMap { minimumSizes[$0]?.width }.max() ?? 0) / length
        return min(max(desired, left, 0.15), max(0.15, min(0.85, 1 - right)))
    }

    /// Only keep minima which fit in the canvas and survive a retry. A stale
    /// maximized frame must not permanently prevent a group from shrinking.
    func accommodate(_ issues: Set<String>, plan: Plan, on display: Display) -> Bool {
        let area = display.usable.insetBy(dx: options.gap, dy: options.gap)
        guard let before = desktops[display.id]?.space.state else { return false }
        let maximum = GroupFrame.content(in: area)
        for (id, group) in plan.groups {
            let constrained = issues.intersection(group.panes.keys)
            guard !constrained.isEmpty else { continue }
            for member in constrained {
                guard let wanted = group.panes[member], let initial = access.currentFrame(member),
                      initial.width > wanted.width + 6 || initial.height > wanted.height + 6,
                      let actual = access.setFrame(wanted.integral, for: member) else { continue }
                var size = minimumSizes[member] ?? .zero
                if actual.width > wanted.width + 6 && actual.width <= maximum.width && actual.width == initial.width {
                    size.width = actual.width
                }
                if actual.height > wanted.height + 6 && actual.height <= maximum.height && actual.height == initial.height {
                    size.height = actual.height
                }
                if size != .zero { minimumSizes[member] = size }
            }
            let fitted = GroupFrame.fit(group.outer, inside: area, minimum: minimum(for: group))
            let ratio = splitRatio(for: group, width: fitted.width, desired: before.groups?[id]?.split ?? 0.5)
            desktops[display.id]?.space.change(record: false) { view in
                view.editGroup(id) { item in
                    if fitted != group.outer && before.zoom == nil && before.selection == nil { item.place(fitted, in: area) }
                    if item.split != nil { item.split = ratio }
                }
            }
        }
        return before != desktops[display.id]?.space.state
    }

    private func track(_ finished: Bool, following: String? = nil, _ update: (inout ViewState, Plan) -> Void) {
        guard var start = groupDrag ?? arrangement.plans[selected].map({ GroupDrag(plan: $0, state: state) }) else {
            if finished { resizing = false; groupDrag = nil }
            return
        }
        var next = start.state
        update(&next, start.plan)
        if !finished, next == start.last { return }
        // Don't re-render the control center behind the user's apps on every
        // input. If the preview itself is being edited, keep it live.
        if (finished || controlVisible), next != state {
            desktop.space.change(record: !start.recorded) { $0 = next }
            start.recorded = true
        }
        resizing = !finished
        start.last = next
        groupDrag = finished ? nil : start
        apply(screen, force: finished, redraw: finished, following: finished ? nil : following,
              preview: finished ? nil : next)
        if finished { persist() }
    }

    /// Ends a drag wherever it got to when its last event never arrived.
    func finishDrag(on display: Display) {
        guard resizing else { return }
        selected = display.id
        if let last = groupDrag?.last {
            track(true) { view, _ in view = last }
        } else {
            resizing = false
            apply(display, force: true)
            persist()
        }
    }

    func changeFrame(_ id: UUID, to proposed: CGRect, finished: Bool, following: String? = nil) {
        let area = canvas
        track(finished, following: following) { view, plan in
            guard let group = plan.groups[id] else { return }
            let target = GroupFrame.fit(proposed, inside: area, minimum: minimum(for: group))
            if target == group.outer { return }
            view.zoom = nil
            view.selection = nil
            view.editGroup(id) { g in
                g.place(target, in: area)
                if let split = g.split { g.split = splitRatio(for: group, width: target.width, desired: split) }
            }
        }
    }

    func slideDivider(_ id: UUID, to x: CGFloat, finished: Bool, following: String? = nil) {
        track(finished, following: following) { view, plan in
            guard let g = plan.groups[id], g.divider != nil else { return }
            let distance = x - g.content.minX - GroupFrame.gutter / 2
            let ratio = splitRatio(for: g, width: g.outer.width, desired: distance / max(1, g.content.width - GroupFrame.gutter))
            view.editGroup(id) { $0.split = ratio }
        }
    }

    func trackNativeResize(id: String, original: CGRect, actual: CGRect, finished: Bool) {
        guard let plan = groupDrag?.plan ?? arrangement.plans[selected],
              let tile = plan.layout.tiles.first(where: { $0.windows.contains(id) }) else {
            if finished { resizing = false; groupDrag = nil }
            return
        }
        if let group = plan.groups[tile.id] {
            var outer = group.outer
            let dx = actual.minX - original.minX, dy = actual.minY - original.minY
            let dw = actual.width - original.width, dh = actual.height - original.height
            if let pair = group.pair, let divider = group.divider, abs(dw) > 0 {
                let left = id == pair[0]
                let inner = left ? abs(dx) < 1 : abs(actual.maxX - original.maxX) < 1
                if inner {
                    slideDivider(tile.id, to: divider.midX + (left ? dw : dx), finished: finished, following: id)
                    return
                }
            }
            outer.origin.x += dx
            outer.origin.y += dy
            outer.size.width += dw
            outer.size.height += dh
            changeFrame(tile.id, to: outer, finished: finished, following: id)
        } else {
            track(finished, following: id) { state, _ in
                state.resizeAdjacent(tile: tile.frame, original: original, actual: actual, seams: plan.layout.seams)
            }
        }
    }

    func scaleGroup(_ id: UUID, from rect: CGRect, by factor: CGFloat, around pointer: CGPoint, finished: Bool) {
        let scale = min(max(factor, 0.12), max(canvas.width / rect.width, canvas.height / rect.height))
        var target = CGRect(x: pointer.x + (rect.minX - pointer.x) * scale,
                            y: pointer.y + (rect.minY - pointer.y) * scale,
                            width: rect.width * scale, height: rect.height * scale)
        if let group = arrangement.plans[selected]?.groups[id] {
            let size = minimum(for: group)
            target = GroupFrame.fit(target, inside: canvas, minimum: size)
        }
        changeFrame(id, to: target, finished: finished)
    }

    func handleMagnification(_ event: NSEvent) {
        let ending = !event.phase.intersection([.ended, .cancelled]).isEmpty
        if event.phase.contains(.began) { finishMagnification() }
        if magnification == nil {
            guard options.gestures, authorized, !resizing, !monitor.tracking, !ending,
                  event.modifierFlags.contains(.option) else { return }
            selectDisplayAtPointer()
            let p = NSEvent.mouseLocation
            guard let plan = arrangement.plans[selected] else { return }
            let tile = plan.layout.tiles.filter { $0.frame.contains(p) }
                .first(where: { $0.windows.contains(focused ?? "") }) ?? plan.layout.tiles.first { $0.frame.contains(p) }
            let group = tile.flatMap { plan.groups[$0.id] }
            magnification = GroupMagnification(display: selected, tile: group == nil ? nil : tile?.id,
                                               origin: group?.outer ?? canvas, pointer: p)
        }
        guard var gesture = magnification else { return }
        if ending || !event.modifierFlags.contains(.option) { finishMagnification(); return }
        gesture.amount += event.magnification
        selected = gesture.display
        if let id = gesture.tile {
            if abs(gesture.amount) > 0.01 || groupDrag != nil {
                scaleGroup(id, from: gesture.origin, by: exp(gesture.amount), around: gesture.pointer, finished: false)
            }
        } else if !gesture.stepped && abs(gesture.amount) > 0.14 {
            perform(gesture.amount > 0 ? .zoomIn : .zoomOut, activate: true)
            gesture.stepped = true
        }
        magnification = gesture
        endGesture?.cancel()
        endGesture = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { self?.finishMagnification() }
        }
    }

    private func finishMagnification() {
        endGesture?.cancel()
        defer { magnification = nil }
        guard let gesture = magnification, let id = gesture.tile, resizing else { return }
        selected = gesture.display
        scaleGroup(id, from: gesture.origin, by: exp(gesture.amount), around: gesture.pointer, finished: true)
    }
}

extension ViewState {
    mutating func resizeAdjacent(tile: CGRect, original: CGRect, actual: CGRect, seams: [LayoutSeam]) {
        for seam in seams {
            let divider = seam.frame
            let delta: CGFloat
            if seam.vertical {
                guard tile.maxY > divider.minY, tile.minY < divider.maxY else { continue }
                if abs(divider.minX - tile.maxX) < 1 { delta = actual.maxX - original.maxX }
                else if abs(divider.maxX - tile.minX) < 1 { delta = actual.minX - original.minX }
                else { continue }
            } else {
                guard tile.maxX > divider.minX, tile.minX < divider.maxX else { continue }
                if abs(divider.minY - tile.maxY) < 1 { delta = actual.maxY - original.maxY }
                else if abs(divider.maxY - tile.minY) < 1 { delta = actual.minY - original.minY }
                else { continue }
            }
            guard abs(delta) > 0.5 else { continue }
            let length = seam.vertical ? seam.bounds.width : seam.bounds.height
            layout.resize(seam.id, ratio: seam.ratio + delta / max(1, length))
            preset = nil
        }
    }
}
