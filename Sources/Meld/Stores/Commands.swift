import AppKit
import MeldCore

extension MeldStore {
    /// At confirmation time, refuse stale or example IDs and keep all other
    /// floating windows where they are. The first selection becomes active.
    @discardableResult
    func mergeWindows(_ ordered: [String]) -> Bool {
        guard authorized, WindowAccess.trusted, Set(ordered).count >= 2,
              Set(visibleIDs).isSuperset(of: ordered), let first = ordered.first,
              ordered.allSatisfy({ access.currentFrame($0) != nil }) else {
            refresh()
            return false
        }
        let frame = preferredFrame(first)
        let area = canvas
        desktop.space.change { view in
            let keep = view.layout.node(for: first).map { view.layout.windows(in: $0).count > 1 } ?? false
            view.merge(ordered)
            if let node = view.layout.node(for: first), let frame, !keep || view.groups?[node]?.frame == nil {
                view.editGroup(node) { $0.place(frame, in: area) }
            }
        }
        commit(activate: first, force: true)
        return true
    }

    func external(_ command: MeldCommand) {
        selectDisplayAtPointer()
        switch command {
        case .settings, .open: break
        default:
            if authorized {
                if windows.isEmpty { receive(access.scan(excluding: options.excluded)) }
                let focusOnly: Bool
                switch command {
                case .frameWindow, .dock, .float, .neighbour, .nextTab, .previousTab: focusOnly = true
                default: focusOnly = false
                }
                if let id = access.focusedID(), let window = window(id), window.onScreen {
                    focused = id
                    if focusOnly, let display = displays.owner(of: window.frame) { selected = display.id }
                } else if NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid() {
                    focused = nil
                    if focusOnly { toast("当前窗口无法排列"); return }
                }
            }
        }
        perform(command, activate: true)
    }

    func perform(_ command: MeldCommand, activate: Bool = false) {
        let id = current
        switch command {
        case .open:
            page = .layout
            present()
        case let .settings(pane):
            page = pane == "shortcuts" ? .keys : .preferences
            present()
        case .arrange: arrange(.grid)
        case .floatAll:
            desktop.space.change { $0 = ViewState() }
            commit()
        case .float:
            if let id { detach(id, activate: activate) }
        case .dock(let edge):
            if let id {
                let target = edge == .center ? managed.first { $0 != id } ?? visibleIDs.first { $0 != id } : nil
                dock(id, edge: edge, target: target, activate: activate)
            }
        case .saveView(let number): save(number)
        case .view(let number): recall(number, activate: activate)
        case .back:
            desktop.space.back()
            commit()
        case .forward:
            desktop.space.forward()
            commit()
        case .everything:
            desktop.space.change { $0.zoom = nil; $0.selection = nil }
            commit(force: true)
        case .zoomOut:
            if state.zoom == nil, state.selection == nil, let id, let node = state.layout.node(for: id),
               let group = arrangement.plans[selected]?.groups[node] {
                let r = group.outer
                scaleGroup(node, from: r, by: 0.82, around: CGPoint(x: r.midX, y: r.midY), finished: true)
                return
            }
            desktop.space.change {
                if let zoom = $0.zoom {
                    let parent = $0.layout.parent(of: zoom)
                    $0.zoom = parent == $0.layout.rootID ? nil : parent
                }
                else { $0.selection = nil }
            }
            commit()
        case .zoomIn:
            let pointer = NSEvent.mouseLocation
            let underPointer = arrangement.plans[selected]?.layout.tiles.first { $0.frame.contains(pointer) }?.active
            guard let target = underPointer ?? id else { return }
            guard let child = state.child(towards: target, hidden: hidden) else {
                if let node = state.layout.node(for: target), state.groups?[node]?.frame != nil, state.zoom == nil {
                    focus(target, activate: activate)
                }
                return
            }
            desktop.space.change { $0.zoom = child }
            commit(activate: activate && target != ViewState.desktop ? target : nil)
        case .frameWindow:
            if let id { focus(id, activate: activate) }
        case .frameDesktop:
            focus(ViewState.desktop, activate: false)
        case .toggleDesktop:
            guard !managed.isEmpty else { return }
            desktop.space.change { view in
                if view.layout.node(for: ViewState.desktop) == nil {
                    view.layout.dock(ViewState.desktop, at: .right)
                } else { view.remove(ViewState.desktop) }
                view.zoom = nil
                view.selection = nil
                view.preset = nil
            }
            commit()
        case .neighbour(let edge):
            guard let id, let node = state.layout.node(for: id) else { return }
            var unfocused = state
            unfocused.zoom = nil
            let layout = unfocused.project(in: canvas, hidden: hidden, gap: options.gap)
            if let next = layout.neighbour(of: node, edge: edge), next.active != ViewState.desktop {
                select(next.active, activate: activate)
            }
        case .nextTab, .previousTab:
            guard let id, let node = state.layout.node(for: id) else { return }
            let tabs = state.layout.windows(in: node).filter(Set(visibleIDs).contains)
            if let index = tabs.firstIndex(of: id), tabs.count > 1 {
                let step = command == .nextTab ? 1 : -1
                select(tabs[(index + step + tabs.count) % tabs.count], activate: activate)
            }
        case .splitFinder:
            splitFinder(beside: id)
        }
    }

    func arrange(_ preset: Preset, ids: [String]? = nil) {
        var list = ids ?? visibleIDs
        if ids == nil, let focused, let index = list.firstIndex(of: focused), index != 0 {
            list.insert(list.remove(at: index), at: 0)
        }
        guard !list.isEmpty else { toast("当前显示器没有可排列的窗口"); return }
        let frame = preset == .tabs ? preferredFrame(list[0]) : nil
        let area = canvas
        desktop.space.change { view in
            view = ViewState(layout: preset.make(list), preset: preset)
            if let frame, let node = view.layout.rootID { view.editGroup(node) { $0.place(frame, in: area) } }
        }
        focused = list.first
        commit(force: true)
    }

    func select(_ id: String, activate: Bool = false) {
        guard id != ViewState.desktop, let node = state.layout.node(for: id) else { return }
        focused = id
        let move = state.zoom.map { !state.layout.windows(in: $0).contains(id) } ?? false
        desktop.space.change(record: move) { view in
            if view.outsideFrame.contains(id) { view.selection = nil }
            if move { view.zoom = node }
            view.layout.select(id)
        }
        commit(activate: activate ? id : nil)
    }

    func focus(_ id: String, activate: Bool) {
        guard id == ViewState.desktop || visibleIDs.contains(id) else { return }
        if id != ViewState.desktop { focused = id }
        let area = canvas
        desktop.space.change { view in
            if view.outsideFrame.contains(id) { view.selection = nil }
            if view.layout.node(for: id) == nil {
                view.layout.dock(id, at: .right)
                view.preset = nil
            }
            let node = view.layout.node(for: id)
            if let node, node == view.layout.rootID, view.layout.windows(in: node).count > 1,
               view.zoom == nil, (view.groups?[node]?.placed(in: area) ?? area) == area {
                let smaller = area.insetBy(dx: area.width * 0.13, dy: area.height * 0.13)
                view.editGroup(node) { $0.place(GroupFrame.fit(smaller, inside: area), in: area) }
            } else {
                view.zoom = view.zoom == node ? nil : node
            }
            view.layout.select(id)
        }
        commit(activate: activate && id != ViewState.desktop ? id : nil, force: true)
    }

    func frame(_ selection: CGRect, projection: LayoutResult, activate: Bool) {
        let chosen = projection.tiles.filter { tile in
            guard tile.active != ViewState.desktop else { return false }
            let overlap = tile.frame.intersection(selection)
            return selection.contains(CGPoint(x: tile.frame.midX, y: tile.frame.midY)) ||
                (!overlap.isNull && overlap.width * overlap.height >= tile.frame.width * tile.frame.height * 0.35)
        }
        guard let first = chosen.first else { toast("请框住窗口中心"); return }
        desktop.space.change { $0.frame(Set(chosen.flatMap(\.windows))) }
        focused = first.active
        commit(activate: activate ? first.active : nil, force: true)
    }

    func dock(_ id: String, edge: DockEdge, target: String? = nil, activate: Bool = false) {
        guard id != ViewState.desktop else { return }
        for other in displays where other.id != selected && desktops[other.id]?.space.state.ids.contains(id) == true {
            desktops[other.id]?.space.change(record: false) { $0.remove(id) }
            arrangement.forget(id)
            apply(other)
        }
        let frame = edge == .center && target.flatMap({ state.layout.node(for: $0) }) == nil
            ? target.flatMap(preferredFrame) : nil
        let area = canvas
        desktop.space.change { view in
            if edge != .center, let target, let node = view.layout.node(for: target) {
                view.editGroup(node) { $0.frame = nil }
            }
            view.dock(id, edge: edge, target: target)
            if let node = view.layout.node(for: id), let frame {
                view.editGroup(node) { $0.place(frame, in: area) }
            }
        }
        focused = id
        commit(activate: activate ? id : nil, force: true)
    }

    func detach(_ id: String, activate: Bool = false, keepPosition: Bool = false) {
        guard state.ids.contains(id) else { return }
        if keepPosition { arrangement.forget(id) }
        desktop.space.change { view in
            // Dissolve a two-window standalone container without maximizing
            // the other app when its last companion is dragged out.
            if let node = view.layout.node(for: id), node == view.layout.rootID,
               view.layout.windows(in: node).count == 2 {
                view = ViewState()
            } else {
                view.remove(id)
            }
        }
        commit()
        if activate && authorized { access.raise(id, activate: true) }
    }

    func resize(_ node: UUID, ratio: Double, finished: Bool) {
        let first = !resizing
        resizing = !finished
        desktop.space.change(record: first) { view in
            view.preset = nil
            view.layout.resize(node, ratio: min(0.92, max(0.08, ratio)))
        }
        apply(screen, force: finished, redraw: finished)
        if finished { persist() }
    }

    func save(_ slot: Int) {
        guard !managed.isEmpty else { toast("请先将窗口放入布局"); return }
        desktop.space.save(slot)
        persist()
        toast("已保存到视图 \(slot)")
    }

    func recall(_ slot: Int, activate: Bool = false) {
        desktop.reconnect(items)
        guard let view = space.views[slot] else { toast("视图 \(slot) 尚未保存"); return }
        let available = Set(visibleIDs)
        let members = view.state.ids.filter(available.contains)
        guard !members.isEmpty else { toast("这个视图的窗口未打开"); return }
        desktop.space.change { $0 = view.state }
        let first = state.layout.render(in: screen.usable, zoom: state.zoom, hidden: hidden)
            .tiles.first(where: { $0.active != ViewState.desktop })?.active
        focused = first
        commit(activate: activate ? first : nil, force: true)
        if members.count < view.state.ids.count { toast("已恢复 \(members.count) 个窗口，其他窗口未打开") }
    }

    func rename(_ slot: Int, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        desktop.space.views[slot]?.name = clean.isEmpty ? "视图 \(slot)" : String(clean.prefix(30))
        persist()
    }

    func removeView(_ slot: Int) {
        desktop.space.views[slot] = nil
        persist()
    }

    private func splitFinder(beside id: String?) {
        guard authorized else { toast("连接桌面后可以打开访达"); return }
        guard !options.excluded.contains("com.apple.finder") else { toast("访达已被排除"); return }
        let previous = Set(windows.filter { $0.bundleID == "com.apple.finder" }.map(\.id))
        let destination = selected
        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
        Task { [weak self] in
            for _ in 0..<6 {
                try? await Task.sleep(for: .milliseconds(270))
                guard let self, self.authorized, !self.stopped, self.selected == destination else { return }
                let list = self.access.scan(excluding: self.options.excluded)
                self.receive(list)
                if let finder = self.items.first(where: {
                    $0.bundleID == "com.apple.finder" && $0.id != id &&
                    (!previous.contains($0.id) || $0.id == self.access.focusedID())
                }) {
                    self.dock(finder.id, edge: .right, target: id, activate: true)
                    return
                }
            }
            self?.toast("访达未在当前显示器打开新窗口")
        }
    }
}
