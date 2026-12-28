import AppKit
import MeldCore
import Observation

@MainActor @Observable
final class MeldStore {
    static let margin: CGFloat = 10

    var page: Page = .groups { didSet { if page != .groups { previews.clear() } } }
    var displays = [Display]()
    var selected = Display.example.id
    var desktops = [String: Desktop]()
    var windows: [ManagedWindow] = []
    var authorized = false
    var options: Options
    var notice: String?
    var limits = Set<String>()
    var focused: String?
    var showingGuide = false
    var showingMerge = false
    var mergeSeed: String?
    var controlVisible = false { didSet { if !controlVisible { previews.clear() } } }
    let previews = WindowPreviews()

    @ObservationIgnored let access = WindowAccess()
    @ObservationIgnored let arrangement: Arrangement
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored lazy var overlays = DesktopOverlays(store: self)
    @ObservationIgnored lazy var monitor = InputMonitor(store: self)
    @ObservationIgnored lazy var appObserver = AppWindowObserver { [weak self] in
        self?.scheduleRefresh(delay: .milliseconds(35), followUp: true)
    }
    @ObservationIgnored var present: () -> Void = {}
    @ObservationIgnored var dismissControl: () -> Void = {}
    @ObservationIgnored var timer: Timer?
    @ObservationIgnored var clearNotice: Task<Void, Never>?
    @ObservationIgnored var pendingRefresh: Task<Void, Never>?
    @ObservationIgnored var pendingTab: PendingTabSelection?
    @ObservationIgnored var displayObservers: [NSObjectProtocol] = []
    @ObservationIgnored var resizing = false
    @ObservationIgnored var groupDrag: GroupDrag?
    @ObservationIgnored var magnification: GroupMagnification?
    @ObservationIgnored var endGesture: Task<Void, Never>?
    @ObservationIgnored var minimumSizes: [String: CGSize] = [:]
    @ObservationIgnored var snapshots: [String: WindowSnapshot] = [:]
    @ObservationIgnored var stopped = false
    @ObservationIgnored private var lastFocus: String?
    @ObservationIgnored private var lastFrontPID: pid_t?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var lastVisible = [String: Set<String>]()
    @ObservationIgnored private var wantsFollowUp = false
    @ObservationIgnored private var spaceChangedAt: TimeInterval = -.infinity

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        arrangement = Arrangement(access)
        options = defaults.data(forKey: "options").flatMap { try? JSONDecoder().decode(Options.self, from: $0) } ?? Options()
        configureExample()
    }

    var screen: Display { displays.first { $0.id == selected } ?? displays.first ?? .example }
    var desktop: Desktop {
        get { desktops[selected] ?? Desktop() }
        set { desktops[selected] = newValue }
    }
    var state: GroupState { desktop.state }
    var items: [ManagedWindow] { available(on: screen) }
    var withdrawnIDs: Set<String> { Set(windows.lazy.filter(\.withdrawn).map(\.id)) }
    var visibleIDs: [String] { items.map(\.id) }
    var managed: [String] { state.ids.filter(Set(visibleIDs).contains) }
    var visibleGroups: [WindowGroup] {
        let visible = Set(visibleIDs)
        return state.groups.filter { $0.windows.contains(where: visible.contains) }
    }
    var activeGroup: WindowGroup? {
        let current = visibleGroups
        if let focused, let group = current.first(where: { $0.windows.contains(focused) }) { return group }
        return current.last
    }
    var activeGroupTarget: String? {
        guard let group = activeGroup else { return nil }
        let visible = Set(visibleIDs)
        return visible.contains(group.active) ? group.active : group.windows.first(where: visible.contains)
    }

    func available(on display: Display) -> [ManagedWindow] {
        // At drop time, and after quitting Meld, a member's native frame can
        // still be on its original monitor. Its group determines the destination.
        var assigned = [String: String]()
        for screen in displays {
            for id in desktops[screen.id]?.state.ids ?? [] { assigned[id] = screen.id }
        }
        let hidden = access.tabsNeedingPeer.union(withdrawnIDs)
        let candidates = windows.filter { item in
            guard (item.onScreen && !item.minimized) || hidden.contains(item.id) || access.isRestoring(item.id),
                  !options.excluded.contains(item.bundleID) else { return false }
            if let owner = assigned[item.id] {
                if let app = desktops[owner]?.references[item.id]?.app, app != item.bundleID { return false }
                return owner == display.id
            }
            return displays.owner(of: item.frame)?.id == display.id
        }
        guard !hidden.isEmpty else { return candidates }
        let tabs = TabVisibility.available(in: desktops[display.id]?.state ?? GroupState(),
                                           onScreen: Set(candidates.map(\.id)), hidden: hidden)
        return candidates.filter { tabs.contains($0.id) }
    }

    func window(_ id: String) -> ManagedWindow? { windows.first { $0.id == id } }

    func start() {
        guard timer == nil else { return }
        let changed: @Sendable (Notification) -> Void = { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
        displayObservers = [
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                    object: nil, queue: .main, using: changed),
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                               object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleSpaceChange() }
            },
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didHideApplicationNotification,
                                                               object: nil, queue: .main, using: changed),
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didUnhideApplicationNotification,
                                                               object: nil, queue: .main, using: changed),
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                               object: nil, queue: .main, using: changed)
        ]
        timer = Timer.scheduledTimer(withTimeInterval: 1.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer?.tolerance = 0.2
        refresh()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        pendingTab = nil
        endGesture?.cancel()
        pendingRefresh?.cancel()
        timer?.invalidate()
        timer = nil
        for observer in displayObservers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        displayObservers = []
        appObserver.stop()
        monitor.stop()
        overlays.hide()
        previews.clear()
        snapshots.removeAll()
        persist()
        if authorized {
            arrangement.restoreAll(displays: displays)
            access.restoreTabs(access.trackedTabIDs, retryPending: true)
        }
    }

    private func configureExample() {
        displays = [.example]
        selected = Display.example.id
        desktops = [selected: .example]
        windows = ManagedWindow.examples
        focused = windows.first?.id
        limits = []
    }

    func updateOptions(_ new: Options) {
        let old = options
        options = new
        defaults.set(try? JSONEncoder().encode(new), forKey: "options")
        if !authorized { return }
        let visibilityChanged = new.singleWindowInMissionControl != old.singleWindowInMissionControl
        if visibilityChanged && !new.singleWindowInMissionControl {
            pendingTab = nil
            access.restoreTabs(access.trackedTabIDs, retryPending: true)
        }
        if new.excluded != old.excluded || visibilityChanged {
            let excluded = windows.filter { new.excluded.contains($0.bundleID) }.map(\.id)
            for display in displays {
                for id in excluded { desktops[display.id]?.state.remove(id) }
                apply(display, force: visibilityChanged)
            }
            persist()
            scheduleRefresh()
        }
    }

    private func connect() {
        loaded = false
        desktops = defaults.data(forKey: "desktops").flatMap {
            try? JSONDecoder().decode([String: Desktop].self, from: $0)
        } ?? [:]
        if !options.restore { desktops.removeAll() }
        focused = nil
        windows = []
        displays = Display.current()
        selectDisplayAtPointer()
        monitor.start()
    }

    func selectDisplayAtPointer() {
        guard authorized else { return }
        let id = displays.first { $0.frame.contains(NSEvent.mouseLocation) }?.id ?? displays.first?.id
        if let id, id != selected { selected = id }
    }

    func managedPIDs() -> Set<pid_t> {
        let ids = Set(desktops.values.flatMap(\.state.ids))
        let running = Set(windows.map(\.pid))
        return Set(ids.compactMap { window($0)?.pid ?? snapshots[$0]?.pid }.filter(running.contains))
    }

    func syncAppObserver() {
        guard authorized, !stopped else { appObserver.stop(); return }
        appObserver.watch(pids: managedPIDs())
    }

    func recordSnapshots(for list: [ManagedWindow]) {
        let activeIDs = Set(desktops.values.flatMap(\.state.ids))
        snapshots = snapshots.filter { activeIDs.contains($0.key) }
        let onScreenByPID = Dictionary(grouping: list.filter(\.onScreen), by: \.pid)
        for item in list where item.onScreen && activeIDs.contains(item.id) {
            let peers = Set((onScreenByPID[item.pid] ?? []).filter { $0.id != item.id }.map(\.id))
            var existingPeers = snapshots[item.id]?.samePIDPeers ?? []
            existingPeers.formUnion(peers)
            snapshots[item.id] = WindowSnapshot(window: item, samePIDPeers: existingPeers)
        }
        syncAppObserver()
    }

    func handleSpaceChange() {
        spaceChangedAt = ProcessInfo.processInfo.systemUptime
        pendingTab = nil
        refresh()
    }

    func scheduleRefresh(delay: Duration = .milliseconds(35), followUp: Bool = false) {
        guard authorized, !stopped else { return }
        if followUp { wantsFollowUp = true }
        pendingRefresh?.cancel()
        pendingRefresh = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.authorized, !self.stopped else { return }
            if self.resizing || self.monitor.tracking || self.access.isRefreshing {
                self.scheduleRefresh(delay: .milliseconds(80), followUp: followUp)
                return
            }
            self.refresh()
        }
    }

    func refresh() {
        guard !stopped, !resizing, !monitor.tracking else { return }
        let trusted = WindowAccess.trusted
        if trusted != authorized {
            authorized = trusted
            lastVisible = [:]
            if trusted {
                connect()
            } else {
                appObserver.stop()
                pendingRefresh?.cancel()
                snapshots.removeAll()
                monitor.stop()
                overlays.hide()
                previews.clear()
                configureExample()
            }
        }
        guard trusted else { return }
        let members = options.singleWindowInMissionControl ? groupedWindowIdentities() : []
        access.refresh(excluding: options.excluded, trackedPIDs: managedPIDs(), grouped: members) { [weak self] list in
            guard let self, self.authorized, !self.stopped, !self.monitor.tracking, !self.resizing else { return }
            self.receive(list)
        }
    }

    func receive(_ list: [ManagedWindow]) {
        let screens = Display.current()
        let screenChange = screens != displays
        if screenChange {
            displays = screens
            pendingTab = nil
            if !screens.contains(where: { $0.id == selected }) { selectDisplayAtPointer() }
        }
        let previous = windows
        if list != windows { windows = list }
        let (arrived, restored) = access.reconcileHiddenApps()
        if screenChange || !options.singleWindowInMissionControl { restoreReleasedTabs() }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // Do not synchronously query an app that is still processing a drop.
        let settling = monitor.settlingID
        let movingFront = settling.flatMap(window)?.pid == front && settling != nil
        let frontWindow = movingFront ? nil : access.focusedID()
        let id = frontWindow.flatMap { access.hiddenIDs.contains($0) ? nil : $0 }
        let focusChanged = lastFocus != id || front != lastFrontPID
        if focusChanged {
            lastFrontPID = front
            lastFocus = id
            if let id { focused = id }
        }
        let allCurrentIDs = Set(list.map(\.id))
        let allManagedBefore = Set(desktops.values.flatMap(\.state.ids))
        let withdrawn = withdrawnIDs
        let returning = Set(previous.lazy.filter(\.withdrawn).map(\.id))
        let inSpaceTransition = ProcessInfo.processInfo.systemUptime - spaceChangedAt < 0.8
        var anyReplaced = false
        var hasUnmatchedMissing = false
        var changed = screenChange || focusChanged || !loaded
        for display in screens {
            let key = display.id
            let visible = available(on: display)
            let ids = Set(visible.map(\.id))
            var desk = desktops[key] ?? Desktop()
            let before = desk.state
            if !inSpaceTransition {
                let replacements = desk.reconnect(visible, currentIDs: allCurrentIDs, managed: allManagedBefore,
                                                  snapshots: snapshots, targets: arrangement.plans[key]?.targets ?? [:])
                if !replacements.isEmpty {
                    for (old, new) in replacements {
                        if pendingTab?.id == old && pendingTab?.display == key { pendingTab?.id = new }
                        if let minSize = minimumSizes.removeValue(forKey: old) { minimumSizes[new] = minSize }
                        if limits.remove(old) != nil { limits.insert(new) }
                        if focused == old { focused = new }
                        if let previous = snapshots.removeValue(forKey: old), let fresh = window(new),
                           previous.pid == fresh.pid {
                            snapshots[new] = WindowSnapshot(window: fresh, samePIDPeers: previous.samePIDPeers)
                        }
                    }
                    arrangement.replace(replacements)
                    anyReplaced = true
                    changed = true
                }
                if desk.state.ids.contains(where: { !allCurrentIDs.contains($0) }) { hasUnmatchedMissing = true }
            }
            if loaded, let id, focusChanged || returning.contains(id), !arrived.contains(id), !access.isRestoring(id),
               ids.contains(id), desk.state.groupID(for: id) != nil {
                desk.state.select(id)
            }
            if !withdrawn.isEmpty {
                TabVisibility.keepVisiblePane(in: &desk.state, withdrawn: withdrawn, visible: visible)
            }
            if !restored.isEmpty {
                for group in desk.state.groups {
                    let returned = group.windows.filter { restored.contains($0) && ids.contains($0) }
                    if let first = returned.first { desk.state.select(id.flatMap { returned.contains($0) ? $0 : nil } ?? first) }
                }
            }
            let activate = completeTabSelection(on: key, desk: &desk, now: ProcessInfo.processInfo.systemUptime)
            if desktops[key] != desk { desktops[key] = desk }
            let plan = arrangement.plans[key]
            let physical = options.singleWindowInMissionControl
                ? Set(visible.filter { $0.onScreen && !$0.minimized }.map(\.id)) : ids
            let tabsChanged = options.singleWindowInMissionControl &&
                ids.intersection(desk.state.ids) != Set(plan?.projected.flatMap(\.windows) ?? [])
            let visibleChanged = activate != nil || physical != lastVisible[key] || tabsChanged ||
                !ids.isDisjoint(with: restored) || !ids.isDisjoint(with: arrived)
            lastVisible[key] = physical
            let needsRetry = plan?.targets.keys.contains {
                arrangement.away[$0] != nil || arrangement.pending.contains($0)
            } == true || plan?.active.contains(where: access.hiddenIDs.contains) == true
            let activeGroup = id.flatMap { front in plan?.groups.values.first { $0.panes[front] != nil } }
            // A delayed application resize can land well after an activation.
            // Correct it even if two consecutive scans returned the same frame.
            // Never interpret a covered header as a request to enlarge the group.
            var obstructed = Set<String>()
            if loaded, !screenChange, !visibleChanged, before == desk.state,
               NSEvent.pressedMouseButtons & 1 == 0, let plan {
                for (groupID, group) in plan.groups {
                    if let settling, group.panes[settling] != nil { continue }
                    let members = visible.filter { group.panes[$0.id] != nil && plan.active.contains($0.id) &&
                        group.overlapsHeader($0.frame) }
                    let header = overlays.groups[groupID]?.header
                    guard !members.isEmpty || header?.needsBackdrop == true else { continue }
                    obstructed.formUnion(members.map(\.id))
                    let covered = arrangement.protectHeader(groupID, on: key)
                    if header?.needsBackdrop != covered { changed = true }
                    header?.needsBackdrop = covered
                    if !covered {
                        for member in members where limits.contains(member.id) &&
                            access.currentFrame(member.id) == plan.targets[member.id] {
                            limits.remove(member.id)
                        }
                    }
                }
            }
            if loaded, !screenChange, !visibleChanged, !needsRetry, before == desk.state, let id, activeGroup != nil,
               id != settling, !obstructed.contains(id), arrangement.away[id] == nil,
               plan?.active.contains(id) == true, let target = plan?.targets[id],
               let actual = visible.first(where: { $0.id == id })?.frame,
               let old = previous.first(where: { $0.id == id })?.frame,
               actual != old, actual != target, !limits.contains(id), access.currentFrame(id) == actual,
               NSEvent.pressedMouseButtons & 1 == 0 {
                // Green-button zoom, keyboard tiling, or a change initiated by
                // the app itself can change size without a mouse-down event.
                selected = key
                trackNativeResize(id: id, original: target, actual: actual, finished: true)
                changed = true
            } else if visibleChanged || screenChange || !loaded || before != desk.state || needsRetry {
                changed = true
                apply(display, activate: activate, redraw: false)
            } else if focusChanged, let id, let pair = activeGroup?.pair, pair.contains(id) {
                for peer in pair where peer != id { access.raise(peer, activate: false) }
                access.raise(id, activate: false)
            }
        }
        loaded = true
        recordSnapshots(for: list)
        if anyReplaced { persist() }
        if changed { overlays.sync() }
        if wantsFollowUp {
            wantsFollowUp = false
            if hasUnmatchedMissing { scheduleRefresh(delay: .milliseconds(150), followUp: false) }
        }
        if pendingTab != nil || access.needsRestoreCheck { scheduleRefresh(delay: .milliseconds(100)) }
        previews.update(self)
    }

    func persist() {
        guard authorized else { return }
        for screen in displays { desktops[screen.id]?.remember(windows) }
        if let data = try? JSONEncoder().encode(desktops) { defaults.set(data, forKey: "desktops") }
    }

    func apply(_ display: Display, activate: String? = nil, force: Bool = false, redraw: Bool = true,
               following: String? = nil, preview: GroupState? = nil) {
        guard authorized else { return }
        let state = preview ?? desktops[display.id]?.state ?? GroupState()
        let previouslyHidden = access.hiddenIDs
        if let activate, access.isRestoring(activate) {
            access.restoreTabs([activate], retryPending: true)
        }
        if !resizing, !previouslyHidden.isEmpty {
            restoreReleasedTabs()
            if options.singleWindowInMissionControl, ProcessInfo.processInfo.systemUptime - spaceChangedAt >= 0.8,
               let old = arrangement.plans[display.id] {
                let successors = TabVisibility.successors(in: state, previous: old.projected,
                                                         present: Set(windows.map(\.id)).subtracting(withdrawnIDs),
                                                         hidden: access.hiddenIDs)
                access.restoreTabs(successors)
            }
        }
        let availableIDs = Set(available(on: display).map(\.id))
        let staged = overlays.stage?.lifted == true && overlays.stage?.display == display
        if resizing || staged, let base = groupDrag?.plan ?? arrangement.plans[display.id] {
            arrangement.preview(state, on: display, visible: availableIDs, inset: Self.margin)
            overlays.follow(on: display, from: base, following: following)
            if resizing { return }
            overlays.stage?.settle()
        }
        if !access.hiddenIDs.isEmpty {
            let desired = arrangement.plan(state, on: display, visible: availableIDs, inset: Self.margin)
            access.restoreTabs(Set(desired.active).intersection(access.hiddenIDs))
        }
        var frontDropFrame: CGRect?
        if let activate, monitor.settlingID == activate, state.group(containing: activate)?.split == nil,
           window(activate)?.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier {
            frontDropFrame = access.publishedFrame(activate)
        }
        let unavailable = access.hiddenIDs.union(withdrawnIDs)
        var issues = arrangement.apply(state, on: display, displays: displays, visible: availableIDs,
                                       inset: Self.margin, activate: activate, force: force, frontDropFrame: frontDropFrame,
                                       hidden: unavailable)
        let constrained = issues.subtracting(arrangement.pending)
        if !constrained.isEmpty, let plan = arrangement.plans[display.id],
           accommodate(constrained, plan: plan, on: display), let revised = desktops[display.id]?.state {
            issues = arrangement.apply(revised, on: display, displays: displays, visible: availableIDs,
                                       inset: Self.margin, activate: activate, hidden: unavailable)
        }
        hideBackgroundTabs(on: display)
        if previouslyHidden != access.hiddenIDs { scheduleRefresh(delay: .milliseconds(45)) }
        if display.id == selected {
            limits = issues.filter { id in
                if arrangement.pending.contains(id) { return false }
                guard let target = arrangement.plans[display.id]?.targets[id] else { return false }
                return access.currentFrame(id) != target
            }
        }
        if redraw { overlays.sync() }
        if activate == nil, NSApp.isActive { NSApp.mainWindow?.orderFront(nil) }
    }

    func commit(activate: String? = nil, force: Bool = false) {
        if let activate { focused = activate }
        apply(screen, activate: activate, force: force)
        persist()
    }

    func toast(_ message: String) {
        notice = message
        if authorized && !controlVisible { overlays.flash(message, on: screen) }
        clearNotice?.cancel()
        clearNotice = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.notice = nil }
        }
    }
}
