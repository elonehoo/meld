import AppKit
import MeldCore

/// Unhiding an application and reopening its main window are separate
/// operations. Keep the user's choice through both, even if AX focus lags.
struct PendingTabSelection {
    enum Step: Equatable { case wait, reopen, select, cancel }

    let display: String
    let group: UUID
    var id: String
    let activate: Bool
    let started: TimeInterval
    var requestedReopen = false

    mutating func advance(in state: GroupState, window: ManagedWindow?, restoring: Bool, now: TimeInterval) -> Step {
        guard now - started < 5, state.groupID(for: id) == group else { return .cancel }
        guard let window, window.id == id else { return .wait }
        guard !window.minimized else { return .cancel }
        if window.onScreen { return restoring ? .wait : .select }
        if window.withdrawn && !requestedReopen {
            requestedReopen = true
            return .reopen
        }
        return .wait
    }
}

/// Keep the whole tab strip only on the Space where the group is visible.
/// A user-minimized window never belongs to the set managed by Meld.
enum TabVisibility {
    /// A withdrawn tab is selectable but it cannot host the strip. Keep the
    /// other pane visible until the app actually shows its main window.
    static func keepVisiblePane(in state: inout GroupState, withdrawn: Set<String>, visible: [ManagedWindow]) {
        let shown = Set(visible.filter { $0.onScreen && !$0.minimized }.map(\.id))
        for group in state.groups where withdrawn.contains(group.active) {
            if let peer = group.windows.first(where: shown.contains) { state.select(peer) }
        }
    }

    static func available(in state: GroupState, onScreen: Set<String>, hidden: Set<String>) -> Set<String> {
        var tabs = onScreen.subtracting(hidden)
        for group in state.groups where group.windows.contains(where: tabs.contains) {
            tabs.formUnion(group.windows.filter(hidden.contains))
        }
        return tabs
    }

    /// If the last visible pane was closed or detached, reveal its successor.
    /// A window on another Space or minimized by the user is still present.
    static func successors(in state: GroupState, previous: [ProjectedGroup], present: Set<String>,
                           hidden: Set<String>) -> Set<String> {
        var result = Set<String>()
        for old in previous {
            guard let group = state.group(id: old.id),
                  !group.windows.contains(old.active) || !present.contains(old.active),
                  !group.windows.contains(where: { present.contains($0) && !hidden.contains($0) }) else { continue }
            let candidates = group.windows.filter { hidden.contains($0) && present.contains($0) }
            if let first = candidates.first { result.insert(candidates.contains(group.active) ? group.active : first) }
        }
        return result
    }
}

extension MeldStore {
    /// Leave the previous window in place while waiting for the requested
    /// one. A newly visible window need not be the focused AX element yet.
    func completeTabSelection(on display: String, desk: inout Desktop, now: TimeInterval) -> String? {
        guard var request = pendingTab, request.display == display else { return nil }
        let tab = window(request.id)
        switch request.advance(in: desk.state, window: tab, restoring: access.isRestoring(request.id), now: now) {
        case .select:
            pendingTab = nil
            desk.state.select(request.id)
            focused = request.id
            return request.activate ? request.id : nil
        case .cancel:
            pendingTab = nil
        case .reopen:
            pendingTab = request
            if let tab { reopen(tab, activate: request.activate) }
        case .wait:
            break
        }
        return nil
    }

    func groupedWindowIdentities() -> [GroupWindowIdentity] {
        displays.flatMap { display -> [GroupWindowIdentity] in
            guard let desk = desktops[display.id] else { return [] }
            return desk.state.ids.compactMap { id in
                let last = window(id)
                guard let bundle = desk.references[id]?.app ?? last?.bundleID else { return nil }
                return GroupWindowIdentity(id: id, bundleID: bundle, previous: last)
            }
        }
    }

    /// A normal AXRaise cannot reach a window the app has removed from AX.
    /// Request a Dock-style reopen only on an explicit tab click.
    func reopen(_ tab: ManagedWindow, activate: Bool) {
        guard tab.withdrawn, let app = NSRunningApplication(processIdentifier: tab.pid),
              !app.isTerminated, app.bundleIdentifier == tab.bundleID,
              let url = app.bundleURL else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activate
        configuration.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { [weak self] _, _ in
            Task { @MainActor in self?.scheduleRefresh(followUp: true) }
        }
    }

    func restoreReleasedTabs() {
        let hidden = access.hiddenIDs
        guard !hidden.isEmpty else { return }
        let members = Set(displays.flatMap { desktops[$0.id]?.state.ids ?? [] })
        let released = hidden.subtracting(members)
        for id in released { arrangement.restore(id, displays: displays) }
        access.restoreTabs(options.singleWindowInMissionControl ? released : hidden)
    }

    func hideBackgroundTabs(on display: Display) {
        guard options.singleWindowInMissionControl, let plan = arrangement.plans[display.id] else { return }
        let hidden = access.hiddenIDs
        for group in plan.projected where group.id != pendingTab?.group {
            let foreground = group.pair ?? [group.active]
            let background = group.windows.filter { !foreground.contains($0) && !hidden.contains($0) }
            // An app may take a moment to reappear after unhide(). Never
            // hide the previous pane before its replacement actually appears.
            guard !background.isEmpty, foreground.allSatisfy({
                !hidden.contains($0) && !access.isRestoring($0) &&
                !arrangement.pending.contains($0) && access.publishedFrame($0) != nil
            }) else { continue }
            access.hideTabs(background.filter { !arrangement.pending.contains($0) })
        }
    }
}
