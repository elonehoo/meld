import AppKit
import MeldCore
import Observation

@MainActor @Observable
final class MeldStore {
    var page: Page = .layout { didSet { if page != .layout { previews.clear() } } }
    var displays = [Display]()
    var selected = Display.example.id
    var desktops = [String: Desktop]()
    var windows: [ManagedWindow] = []
    var authorized = false
    var options: Options
    var conflicts: [String] = []
    var overviewKey = "Space"
    var notice: String?
    var limits = Set<String>()
    var focused: String?
    var showingGuide = false
    var showingMerge = false
    var controlVisible = false { didSet { if !controlVisible { previews.clear() } } }
    let previews = WindowPreviews()

    @ObservationIgnored let access = WindowAccess()
    @ObservationIgnored let arrangement: Arrangement
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let hotKeys = HotKeys()
    @ObservationIgnored lazy var overlays = DesktopOverlays(store: self)
    @ObservationIgnored lazy var monitor = InputMonitor(store: self)
    @ObservationIgnored var present: () -> Void = {}
    @ObservationIgnored var dismissControl: () -> Void = {}
    @ObservationIgnored var timer: Timer?
    @ObservationIgnored var clearNotice: Task<Void, Never>?
    @ObservationIgnored var displayObservers: [NSObjectProtocol] = []
    @ObservationIgnored var resizing = false
    @ObservationIgnored var groupDrag: GroupDrag?
    @ObservationIgnored var magnification: GroupMagnification?
    @ObservationIgnored var endGesture: Task<Void, Never>?
    @ObservationIgnored var minimumSizes: [String: CGSize] = [:]
    @ObservationIgnored var stopped = false
    @ObservationIgnored private var lastFocus: String?
    @ObservationIgnored private var lastFrontPID: pid_t?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var lastVisible = [String: Set<String>]()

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
    var space: Workspace { desktop.space }
    var state: ViewState { space.state }
    var items: [ManagedWindow] { available(on: screen) }
    var visibleIDs: [String] { items.map(\.id) }
    var managed: [String] { state.ids.filter(Set(visibleIDs).contains) }
    var hidden: Set<String> { state.hidden(visible: Set(visibleIDs)) }
    var current: String? {
        if let focused, visibleIDs.contains(focused) { return focused }
        return managed.first ?? visibleIDs.first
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
        stopped = true
        endGesture?.cancel()
        timer?.invalidate()
        timer = nil
        for observer in displayObservers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        displayObservers = []
        monitor.stop()
        hotKeys.unregister()
        overlays.hide()
        previews.clear()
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

    func configureKeys() {
        hotKeys.unregister()
        conflicts = []
        overviewKey = "Space"
        if authorized && options.keys {
            conflicts = hotKeys.register(alternate: options.alternate) { [weak self] command in
                self?.external(command)
            }
            if hotKeys.overviewUsesZero { overviewKey = "0" }
        }
    }

    func updateOptions(_ new: Options) {
        let old = options
        options = new
        defaults.set(try? JSONEncoder().encode(new), forKey: "options")
        if new.keys != old.keys || new.alternate != old.alternate { configureKeys() }
        if !authorized { return }
        if new.excluded != old.excluded {
            let excluded = windows.filter { new.excluded.contains($0.bundleID) }.map(\.id)
            for display in displays {
                desktops[display.id]?.space.change(record: false) { state in
                    for id in excluded { state.remove(id) }
                }
                apply(display)
            }
            persist()
            refresh()
        } else if new.gap != old.gap {
            for display in displays { apply(display) }
        }
    }

    private func connect() {
        loaded = false
        desktops = defaults.data(forKey: "desktops").flatMap {
            try? JSONDecoder().decode([String: Desktop].self, from: $0)
        } ?? [:]
        if !options.restore {
            for key in desktops.keys {
                desktops[key]?.space.change(record: false) { $0 = ViewState() }
            }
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

    func refresh() {
        guard !stopped, !resizing, !monitor.tracking else { return }
        let trusted = WindowAccess.trusted
        if trusted != authorized {
            authorized = trusted
            lastVisible = [:]
            if trusted {
                connect()
            } else {
                monitor.stop()
                overlays.hide()
                previews.clear()
                configureExample()
            }
            configureKeys()
        }
        guard trusted else { return }
        access.refresh(excluding: options.excluded) { [weak self] list in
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
        var changed = screenChange || focusChanged || !loaded
        for display in screens {
            let key = display.id
            let visible = available(on: display)
            let ids = Set(visible.map(\.id))
            var desk = desktops[key] ?? Desktop()
            if !loaded || screenChange { desk.reconnect(visible) }
            let before = desk.space.state
            if loaded, focusChanged, let id, ids.contains(id), let node = before.layout.node(for: id) {
                desk.space.change(record: false) { state in
                    if state.outsideFrame.contains(id) { state.selection = nil }
                    if let zoom = state.zoom, !state.layout.windows(in: zoom).contains(id) { state.zoom = node }
                    state.layout.select(id)
                }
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
            if loaded, !screenChange, !visibleChanged, before == desk.space.state,
               NSEvent.pressedMouseButtons & 1 == 0, let plan {
                for (node, group) in plan.groups {
                    let members = visible.filter { group.panes[$0.id] != nil && plan.active.contains($0.id) &&
                        group.overlapsHeader($0.frame) }
                    let header = overlays.groups[node]?.header
                    guard !members.isEmpty || header?.needsBackdrop == true else { continue }
                    obstructed.formUnion(members.map(\.id))
                    let covered = arrangement.protectHeader(node, on: key)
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
            } else if visibleChanged || screenChange || !loaded || before != desk.space.state ||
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
        if changed { overlays.sync() }
        previews.update(self)
    }

    func persist() {
        guard authorized else { return }
        for screen in displays { desktops[screen.id]?.remember(windows) }
        if let data = try? JSONEncoder().encode(desktops) { defaults.set(data, forKey: "desktops") }
    }

    func apply(_ display: Display, activate: String? = nil, force: Bool = false, redraw: Bool = true,
               following: String? = nil, preview: ViewState? = nil) {
        guard authorized else { return }
        let state = preview ?? desktops[display.id]?.space.state ?? ViewState()
        let availableIDs = Set(available(on: display).map(\.id))
        let staged = overlays.stage?.lifted == true && overlays.stage?.display == display
        if resizing || staged, let base = groupDrag?.plan ?? arrangement.plans[display.id] {
            arrangement.preview(state, on: display, visible: availableIDs, gap: options.gap)
            overlays.follow(on: display, from: base, following: following)
            if resizing { return }
            overlays.stage?.settle()
        }
        var issues = arrangement.apply(state, on: display, displays: displays, visible: availableIDs,
                                       gap: options.gap, activate: activate, force: force)
        if !issues.isEmpty, let plan = arrangement.plans[display.id],
           accommodate(issues, plan: plan, on: display), let revised = desktops[display.id]?.space.state {
            issues = arrangement.apply(revised, on: display, displays: displays, visible: availableIDs,
                                       gap: options.gap, activate: activate, force: true)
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
