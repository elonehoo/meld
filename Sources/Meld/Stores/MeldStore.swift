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
        windows.filter { $0.onScreen && !$0.minimized && !options.excluded.contains($0.bundleID) &&
            displays.owner(of: $0.frame)?.id == display.id }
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
        stopped = true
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
        if authorized { arrangement.restoreAll(displays: displays) }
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
        if new.excluded != old.excluded {
            let excluded = windows.filter { new.excluded.contains($0.bundleID) }.map(\.id)
            for display in displays {
                for id in excluded { desktops[display.id]?.state.remove(id) }
                apply(display)
            }
            persist()
            refresh()
        }
    }

    private func connect() {
        loaded = false
        desktops = defaults.data(forKey: "desktops").flatMap {
            try? JSONDecoder().decode([String: Desktop].self, from: $0)
        } ?? [:]
        if !options.restore {
            for key in desktops.keys { desktops[key]?.state.clear() }
        }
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
        let ids = desktops.values.flatMap(\.state.ids)
        return Set(ids.compactMap { window($0)?.pid ?? snapshots[$0]?.pid })
    }

    func syncAppObserver() {
        guard authorized, !stopped else { appObserver.stop(); return }
        appObserver.watch(pids: managedPIDs())
    }

    func seedSnapshots(for ids: [String]) {
        let onScreen = windows.filter(\.onScreen)
        for id in ids {
            guard let item = window(id) else { continue }
            let tabs = item.tabTitles.isEmpty && authorized ? access.tabTitles(for: id) : item.tabTitles
            let peers = Set(onScreen.filter { $0.pid == item.pid && $0.id != item.id }.map(\.id))
            var combinedPeers = snapshots[id]?.samePIDPeers ?? []
            combinedPeers.formUnion(peers)
            snapshots[id] = WindowSnapshot(
                id: item.id, pid: item.pid, bundleID: item.bundleID, title: item.title,
                frame: item.frame, tabTitles: tabs.isEmpty ? (snapshots[id]?.tabTitles ?? []) : tabs,
                samePIDPeers: combinedPeers
            )
        }
        syncAppObserver()
    }

    func recordSnapshots(for list: [ManagedWindow]) {
        let activeIDs = Set(desktops.values.flatMap(\.state.ids))
        snapshots = snapshots.filter { activeIDs.contains($0.key) }
        let onScreenByPID = Dictionary(grouping: list.filter(\.onScreen), by: \.pid)
        for item in list where item.onScreen && activeIDs.contains(item.id) {
            let peers = Set((onScreenByPID[item.pid] ?? []).filter { $0.id != item.id }.map(\.id))
            var existingPeers = snapshots[item.id]?.samePIDPeers ?? []
            existingPeers.formUnion(peers)
            let tabs = (snapshots[item.id] == nil && item.tabTitles.isEmpty && authorized)
                ? access.tabTitles(for: item.id) : item.tabTitles
            snapshots[item.id] = WindowSnapshot(
                id: item.id, pid: item.pid, bundleID: item.bundleID, title: item.title,
                frame: item.frame, tabTitles: tabs, samePIDPeers: existingPeers
            )
        }
        syncAppObserver()
    }

    func handleSpaceChange() {
        spaceChangedAt = ProcessInfo.processInfo.systemUptime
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
        access.refresh(excluding: options.excluded, trackedPIDs: managedPIDs()) { [weak self] list in
            guard let self, self.authorized, !self.stopped, !self.monitor.tracking, !self.resizing else { return }
            self.receive(list)
        }
    }

    func receive(_ list: [ManagedWindow]) {
        let screens = Display.current()
        let screenChange = screens != displays
        if screenChange {
            displays = screens
            if !screens.contains(where: { $0.id == selected }) { selectDisplayAtPointer() }
        }
        let previous = windows
        if list != windows { windows = list }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let id = access.focusedID()
        let focusChanged = lastFocus != id || front != lastFrontPID
        if focusChanged {
            lastFrontPID = front
            lastFocus = id
            if let id { focused = id }
        }
        let allCurrentIDs = Set(list.map(\.id))
        let allManagedBefore = Set(desktops.values.flatMap(\.state.ids))
        let inSpaceTransition = ProcessInfo.processInfo.systemUptime - spaceChangedAt < 0.8
        var anyReplaced = false
        var hasUnmatchedMissing = false
        var changed = screenChange || focusChanged || !loaded
        for display in screens {
            let key = display.id
            let visible = available(on: display)
            let ids = Set(visible.map(\.id))
            var desk = desktops[key] ?? Desktop()
            if !loaded || screenChange { desk.reconnect(visible) }
            let before = desk.state
            let missing = inSpaceTransition ? [] : TabReplacement.eligibleMissing(
                in: desk.state, currentIDs: allCurrentIDs
            )
            if !missing.isEmpty {
                let unmanaged = visible.filter { !allManagedBefore.contains($0.id) }
                let replacements = TabReplacement.matches(
                    missing: missing,
                    candidates: unmanaged,
                    snapshots: snapshots,
                    targets: arrangement.plans[key]?.targets ?? [:]
                )
                if !replacements.isEmpty {
                    desk.state.reconnect(replacements)
                    for (old, new) in replacements {
                        if let ref = desk.references.removeValue(forKey: old) { desk.references[new] = ref }
                        if let minSize = minimumSizes.removeValue(forKey: old) { minimumSizes[new] = minSize }
                        if limits.remove(old) != nil { limits.insert(new) }
                        if focused == old { focused = new }
                        if let oldSnap = snapshots.removeValue(forKey: old), let fresh = window(new) {
                            let tabs = fresh.tabTitles.isEmpty ? oldSnap.tabTitles : fresh.tabTitles
                            snapshots[new] = WindowSnapshot(
                                id: new, pid: fresh.pid, bundleID: fresh.bundleID, title: fresh.title,
                                frame: fresh.frame, tabTitles: tabs, samePIDPeers: oldSnap.samePIDPeers
                            )
                        }
                    }
                    arrangement.replace(replacements)
                    anyReplaced = true
                    changed = true
                }
                if replacements.count < missing.count { hasUnmatchedMissing = true }
            }
            if loaded, focusChanged, let id, ids.contains(id), desk.state.groupID(for: id) != nil {
                desk.state.select(id)
            }
            if desktops[key] != desk { desktops[key] = desk }
            let visibleChanged = ids != lastVisible[key]
            lastVisible[key] = ids
            let plan = arrangement.plans[key]
            let activeGroup = id.flatMap { front in plan?.groups.values.first { $0.panes[front] != nil } }
            // A delayed application resize can land well after an activation.
            // Correct it even if two consecutive scans returned the same frame.
            // Never interpret a covered header as a request to enlarge the group.
            var obstructed = Set<String>()
            if loaded, !screenChange, !visibleChanged, before == desk.state,
               NSEvent.pressedMouseButtons & 1 == 0, let plan {
                for (groupID, group) in plan.groups {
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
            if loaded, !screenChange, !visibleChanged, let id, activeGroup != nil,
               !obstructed.contains(id), arrangement.away[id] == nil,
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
            } else if visibleChanged || screenChange || !loaded || before != desk.state ||
                        plan?.targets.keys.contains(where: { arrangement.away[$0] != nil }) == true {
                // The last case is an app that was too busy to bring its
                // window back at the end of a drag.
                changed = true
                apply(display, redraw: false)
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
        let availableIDs = Set(available(on: display).map(\.id))
        let staged = overlays.stage?.lifted == true && overlays.stage?.display == display
        if resizing || staged, let base = groupDrag?.plan ?? arrangement.plans[display.id] {
            arrangement.preview(state, on: display, visible: availableIDs, inset: Self.margin)
            overlays.follow(on: display, from: base, following: following)
            if resizing { return }
            overlays.stage?.settle()
        }
        var issues = arrangement.apply(state, on: display, displays: displays, visible: availableIDs,
                                       inset: Self.margin, activate: activate, force: force)
        if !issues.isEmpty, let plan = arrangement.plans[display.id],
           accommodate(issues, plan: plan, on: display), let revised = desktops[display.id]?.state {
            issues = arrangement.apply(revised, on: display, displays: displays, visible: availableIDs,
                                       inset: Self.margin, activate: activate, force: true)
        }
        if display.id == selected {
            limits = issues.filter { id in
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
