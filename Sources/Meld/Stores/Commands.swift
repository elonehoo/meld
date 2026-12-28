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
        desktop.state.merge(ordered, frame: frame, in: canvas)
        commitMerge(activate: first)
        return true
    }

    func mergeDemoWindows() {
        guard !authorized, visibleIDs.count >= 2 else { return }
        let frame = canvas.insetBy(dx: canvas.width * 0.1, dy: canvas.height * 0.08)
        desktop.state.merge(visibleIDs, frame: frame, in: canvas)
        focused = visibleIDs.first
    }

    func openMerge(preselecting id: String? = nil) {
        mergeSeed = id
        page = .groups
        present()
        showingMerge = true
    }

    func attachWindow(_ id: String, to target: String, activate: Bool = false) {
        guard id != target else { return }
        for other in displays where other.id != selected && desktops[other.id]?.state.ids.contains(id) == true {
            desktops[other.id]?.state.remove(id)
            arrangement.transfer(id, to: selected)
            apply(other)
        }
        let frame: CGRect?
        if state.groupID(for: target) == nil {
            frame = preferredFrame(target) ?? canvas.insetBy(dx: canvas.width * 0.11, dy: canvas.height * 0.08)
        } else {
            frame = nil
        }
        desktop.state.attach(id, to: target, frame: frame, in: canvas)
        focused = id
        commitMerge(activate: activate ? id : nil)
    }

    private func commitMerge(activate: String?) {
        // Use cached window details during a drop. The background refresh
        // collects native tab titles for newly managed applications.
        recordSnapshots(for: windows)
        commit(activate: activate)
        scheduleRefresh()
    }

    func select(_ id: String, activate: Bool = false) {
        guard let group = state.groupID(for: id) else { return }
        pendingTab = nil
        if authorized, options.singleWindowInMissionControl, let tab = window(id), !tab.minimized,
           tab.withdrawn || access.trackedTabIDs.contains(id) {
            pendingTab = PendingTabSelection(display: selected, group: group, id: id, activate: activate,
                                             started: ProcessInfo.processInfo.systemUptime)
            if access.trackedTabIDs.contains(id) { access.restoreTabs([id], retryPending: true) }
            if tab.withdrawn {
                pendingTab?.requestedReopen = true
                reopen(tab, activate: activate)
            }
            scheduleRefresh()
            return
        }
        focused = id
        desktop.state.select(id)
        commit(activate: activate ? id : nil)
    }

    func toggleZoom(_ id: UUID, activate: Bool = false) {
        guard state.group(id: id) != nil else { return }
        let area = canvas
        desktop.state.editGroup(id) { group in
            if group.zoomed {
                group.zoomed = false
            } else if (group.placed(in: area) ?? area) == area {
                let smaller = area.insetBy(dx: area.width * 0.13, dy: area.height * 0.13)
                group.place(GroupFrame.fit(smaller, inside: area), in: area)
                group.zoomed = false
            } else {
                group.zoomed = true
            }
        }
        let active = state.group(id: id)?.active
        commit(activate: activate ? active : nil, force: true)
    }

    func switchTab(step: Int, in groupID: UUID? = nil, activate: Bool = true) {
        guard let group = groupID.flatMap({ state.group(id: $0) }) ?? activeGroup else { return }
        let tabs = group.windows.filter(Set(visibleIDs).contains)
        guard tabs.count > 1 else { return }
        let current = pendingTab.flatMap { tabs.firstIndex(of: $0.id) } ?? tabs.firstIndex(of: group.active) ?? 0
        select(tabs[(current + step + tabs.count) % tabs.count], activate: activate)
    }

    func detach(_ id: String, activate: Bool = false, keepPosition: Bool = false) {
        guard state.ids.contains(id) else { return }
        if keepPosition { arrangement.forget(id) }
        desktop.state.remove(id)
        syncAppObserver()
        commit()
        if activate && authorized { access.raise(id, activate: true) }
    }

    func dissolveGroup(_ id: UUID) {
        guard state.group(id: id) != nil else { return }
        desktop.state.dissolve(id)
        syncAppObserver()
        commit()
    }

    func dissolveAll() {
        let ids = visibleGroups.map(\.id)
        guard !ids.isEmpty else { return }
        for id in ids { desktop.state.dissolve(id) }
        syncAppObserver()
        commit()
    }
}
