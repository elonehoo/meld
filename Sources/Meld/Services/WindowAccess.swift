import AppKit
import ApplicationServices

struct ManagedWindow: Identifiable, Equatable, Sendable {
    let id: String
    let pid: pid_t
    let bundleID: String
    let appName: String
    let title: String
    let frame: CGRect
    let minimized: Bool
    let onScreen: Bool
    /// The original Quartz window still exists but the app has removed
    /// its accessibility window. This tab has no writable AX element.
    let withdrawn: Bool
    let tabTitles: [String]

    init(id: String, pid: pid_t, bundleID: String, appName: String, title: String,
         frame: CGRect, minimized: Bool, onScreen: Bool, tabTitles: [String] = [], withdrawn: Bool = false) {
        self.id = id
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.title = title
        self.frame = frame
        self.minimized = minimized
        self.onScreen = onScreen
        self.withdrawn = withdrawn
        self.tabTitles = tabTitles
    }

    // AppKit can temporarily report AXDialog while an app is hidden or its
    // window minimized. Only retain windows verified before they disappeared.
    static func accepts(subrole: String?, known: Bool, temporarilyHidden: Bool) -> Bool {
        subrole == kAXStandardWindowSubrole || (known && temporarilyHidden && subrole == kAXDialogSubrole)
    }

    // A minimized window, or one moving during the first scan, can have an
    // AX element before Quartz supplies its number. Never keep a temporary
    // UUID once we know the number that survives a restart of Meld.
    static func identifier(pid: pid_t, number: CGWindowID?, previous: String?) -> String {
        if let number { return "\(pid):\(number)" }
        return previous ?? "\(pid):\(UUID().uuidString)"
    }
}

/// WeChat can withdraw its main window without hiding the application.
/// Only keep a saved, uniquely identified group member. In particular a
/// running process alone is insufficient evidence that its window exists.
struct GroupWindowIdentity: Sendable {
    let id: String
    let pid: pid_t
    let bundleID: String
    let number: CGWindowID
    let previous: ManagedWindow?

    init?(id: String, bundleID: String, previous: ManagedWindow? = nil) {
        let parts = id.split(separator: ":")
        guard parts.count == 2, let pid = pid_t(parts[0]), let number = CGWindowID(parts[1]),
              pid > 0, number != kCGNullWindowID, id == "\(pid):\(number)" else { return nil }
        self.id = id
        self.pid = pid
        self.bundleID = bundleID
        self.number = number
        self.previous = previous
    }

    func withdrawnWindow(appName: String, bundle: String, row: [String: Any]?,
                         primaryHeight: CGFloat) -> ManagedWindow? {
        guard bundle == bundleID, previous?.minimized != true, let row,
              row[kCGWindowOwnerPID as String] as? pid_t == pid,
              row[kCGWindowNumber as String] as? CGWindowID == number,
              row[kCGWindowLayer as String] as? Int == 0,
              let dict = row[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dict), WindowGeometry.valid(bounds) else { return nil }
        return ManagedWindow(id: id, pid: pid, bundleID: bundle, appName: appName,
                             title: previous?.title ?? "", frame: WindowGeometry.flip(bounds, primaryHeight: primaryHeight),
                             minimized: false, onScreen: false, withdrawn: true)
    }

    /// A withdrawn window can be absent from optionIncludingWindow but still
    /// listed by optionAll. Use this only for identity, never as proof of
    /// visibility. Query the full inventory at most once per background scan.
    func withdrawnWindow(appName: String, bundle: String, inventory: inout WindowInventory,
                         primaryHeight: CGFloat) -> ManagedWindow? {
        withdrawnWindow(appName: appName, bundle: bundle, row: inventory.row(number),
                        primaryHeight: primaryHeight)
    }
}

struct WindowInventory {
    private var rows: [[String: Any]]?
    private let read: () -> [[String: Any]]

    init(read: @escaping () -> [[String: Any]] = {
        CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }) {
        self.read = read
    }

    mutating func row(_ number: CGWindowID) -> [String: Any]? {
        if rows == nil { rows = read() }
        return rows?.first { $0[kCGWindowNumber as String] as? CGWindowID == number }
    }
}

// AX and Quartz use the top-left of the primary screen, including for windows
// on other displays. NSScreen.main may refer to a completely different screen.
enum WindowGeometry {
    static func flip(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func valid(_ rect: CGRect) -> Bool {
        !rect.isInfinite && rect.origin.x.isFinite && rect.origin.y.isFinite &&
            rect.size.width.isFinite && rect.size.height.isFinite && rect.size.width > 0 && rect.size.height > 0
    }
}

// The public AX API has no window number. Associate AX elements with Quartz
// bounds once, then keep their identities even when tabs have identical frames.
struct WindowOrder {
    struct Entry {
        let number: CGWindowID
        let bounds: CGRect
        let rank: Int
    }

    private var entries: [pid_t: [Entry]] = [:]

    init(_ rows: [[String: Any]]) {
        for (rank, row) in rows.enumerated() {
            guard row[kCGWindowLayer as String] as? Int == 0,
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                  let number = row[kCGWindowNumber as String] as? CGWindowID,
                  let dict = row[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict),
                  WindowGeometry.valid(bounds) else { continue }
            entries[pid, default: []].append(Entry(number: number, bounds: bounds, rank: rank))
        }
    }

    func hasWindows(for pid: pid_t) -> Bool { entries[pid]?.isEmpty == false }

    mutating func take(pid: pid_t, bounds: CGRect, number: CGWindowID?, returningSingleWindow: Bool = false) -> Entry? {
        // A hidden app can recreate its only Quartz window without changing
        // its AX element. Never guess between windows with identical frames.
        let allowNewNumber = returningSingleWindow && entries[pid]?.count == 1
        guard let index = entries[pid]?.firstIndex(where: { entry in
            if let number {
                if entry.number == number { return true }
                if !allowNewNumber { return false }
            }
            let other = entry.bounds
            return abs(bounds.minX - other.minX) <= 2 && abs(bounds.minY - other.minY) <= 2
                && abs(bounds.width - other.width) <= 2 && abs(bounds.height - other.height) <= 2
        }) else { return nil }
        return entries[pid]?.remove(at: index)
    }
}

@MainActor
final class WindowAccess {
    private var records: [String: WindowRecord] = [:]
    private let hiddenApps = HiddenApplications()
    private var hiddenWindowCounts = [String: Int]()
    func isRestoring(_ id: String) -> Bool { hiddenApps.isRestoring(id) }
    var hiddenIDs: Set<String> { hiddenApps.ids }
    var trackedTabIDs: Set<String> { hiddenIDs.union(hiddenApps.pendingIDs) }
    var tabsNeedingPeer: Set<String> {
        hiddenIDs.union(hiddenApps.waitingForPeer(now: ProcessInfo.processInfo.systemUptime))
    }
    var needsRestoreCheck: Bool { hiddenApps.needsFollowUp(now: ProcessInfo.processInfo.systemUptime) }
    private var refreshing = false
    private var revision = 0
    private var writers: [String: LiveFrameWriter] = [:]
    private var queues: [pid_t: DispatchQueue] = [:]

    var isRefreshing: Bool { refreshing }

    static var trusted: Bool { AXIsProcessTrusted() }

    static func requestPermission() {
        guard !trusted else { return }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private var primaryHeight: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    private func snapshot(excluding: Set<String>, trackedPIDs: Set<pid_t>,
                          grouped: [GroupWindowIdentity] = []) -> WindowScan {
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> WindowScan.App? in
            guard app.activationPolicy == .regular, !app.isTerminated, app.isFinishedLaunching,
                  app.processIdentifier != getpid(), let bundleID = app.bundleIdentifier,
                  !excluding.contains(bundleID) else { return nil }
            return .init(pid: app.processIdentifier, bundleID: bundleID,
                         name: app.localizedName ?? bundleID, hidden: app.isHidden)
        }
        return WindowScan(apps: apps, primaryHeight: primaryHeight,
                          previous: Dictionary(grouping: records.values, by: { $0.window.pid }),
                          trackedPIDs: trackedPIDs, transitioning: trackedTabIDs,
                          grouped: Dictionary(grouping: grouped, by: \.pid))
    }

    private func update(_ scan: WindowScan.Result) -> [ManagedWindow] {
        let rows = scan.records
        var next = Dictionary(rows.map { ($0.window.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Some applications replace or omit the AX element while hidden.
        // Keep the last verified tab until the app reappears or quits.
        var retained = scan.withdrawn
        let withdrawnIDs = Set(retained.map(\.id))
        let now = ProcessInfo.processInfo.systemUptime
        for id in trackedTabIDs where next[id] == nil && !withdrawnIDs.contains(id) {
            guard let old = records[id]?.offscreen, hiddenApps.retainMissing(id, now: now),
                  !rows.contains(where: { $0.window.onScreen && $0.window.pid == old.window.pid &&
                      CFEqual($0.element, old.element) }) else { continue }
            next[id] = old
            retained.append(old.window)
        }
        records = next
        var seen = Set<String>()
        return rows.map(\.window).filter { seen.insert($0.id).inserted } + retained
    }

    func scan(excluding: Set<String>, trackedPIDs: Set<pid_t> = []) -> [ManagedWindow] {
        revision &+= 1
        guard Self.trusted else { return update(.init()) }
        return update(snapshot(excluding: excluding, trackedPIDs: trackedPIDs).read())
    }

    /// Use for polling. Ignore a slow scan if an explicit action superseded it.
    func refresh(excluding: Set<String>, trackedPIDs: Set<pid_t> = [], grouped: [GroupWindowIdentity] = [],
                 completion: @escaping @MainActor ([ManagedWindow]) -> Void) {
        guard !refreshing else { return }
        guard Self.trusted else { completion(update(.init())); return }
        refreshing = true
        let request = snapshot(excluding: excluding, trackedPIDs: trackedPIDs, grouped: grouped)
        let current = revision
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let rows = request.read()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshing = false
                guard current == self.revision else { return }
                completion(self.update(Self.trusted ? rows : .init()))
            }
        }
    }

    func focusedID() -> String? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              records.values.contains(where: { $0.window.pid == pid }) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &raw) == .success,
              let focused = raw, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return records.first(where: { CFEqual($0.value.element, focused) })?.key
    }

    func currentFrame(_ id: String) -> CGRect? {
        guard let row = records[id], let rect = AXReader.frame(row.element) else { return nil }
        return WindowGeometry.flip(rect, primaryHeight: primaryHeight)
    }

    func liveFrame(_ id: String) -> CGRect? {
        publishedFrame(id) ?? currentFrame(id)
    }

    /// Only WindowServer can tell us whether a window has actually arrived.
    /// Never fall back to a synchronous AX read while waiting for a drop.
    func publishedFrame(_ id: String) -> CGRect? {
        guard let row = records[id], let number = row.number,
              let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]],
              let entry = rows.first, entry[kCGWindowNumber as String] as? CGWindowID == number,
              entry[kCGWindowOwnerPID as String] as? pid_t == row.window.pid,
              let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
              entry[kCGWindowIsOnscreen as String] as? Bool != false,
              let rect = CGRect(dictionaryRepresentation: bounds), WindowGeometry.valid(rect) else { return nil }
        return WindowGeometry.flip(rect, primaryHeight: primaryHeight)
    }

    func number(for id: String) -> CGWindowID? {
        guard let record = records[id], record.window.onScreen || isRestoring(id) else { return nil }
        return record.number
    }

    /// Do not hide an app if a separate window, a dialog, or a second
    /// visible pane would disappear with it. Query the complete AX list,
    /// before filtering out windows unsuitable for grouping.
    func hideTabs(_ ids: [String]) {
        let candidates = ids.compactMap { records[$0] }
        guard !candidates.isEmpty,
              let screen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return }
        for (pid, rows) in Dictionary(grouping: candidates, by: { $0.window.pid }) {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isHidden, !app.isTerminated,
                  rows.allSatisfy({ $0.window.onScreen && !$0.window.minimized && !isRestoring($0.window.id) &&
                      $0.window.bundleID == app.bundleIdentifier }) else { continue }
            let numbers = Set(rows.compactMap(\.number))
            let visible = Set(screen.compactMap { row -> CGWindowID? in
                guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
                      row[kCGWindowLayer as String] as? Int == 0,
                      (row[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { return nil }
                return row[kCGWindowNumber as String] as? CGWindowID
            })
            guard numbers.count == rows.count, numbers == visible,
                  let count = AXReader.exclusiveWindowCount(rows, pid: pid) else { continue }
            let tabs = Set(rows.map(\.window.id))
            if hiddenApps.hide(app, tabs: tabs, now: ProcessInfo.processInfo.systemUptime) {
                revision &+= 1
                for id in tabs { hiddenWindowCounts[id] = count }
            }
        }
    }

    func restoreTabs(_ ids: Set<String>, retryPending: Bool = false) {
        guard !ids.isEmpty else { return }
        revision &+= 1
        hiddenApps.restore(ids, now: ProcessInfo.processInfo.systemUptime, retryPending: retryPending)
    }

    func reconcileHiddenApps() -> (arrived: Set<String>, external: Set<String>) {
        guard !hiddenWindowCounts.isEmpty || hiddenApps.hasPendingRestores else { return ([], []) }
        let visible = Set(records.values.filter { $0.window.onScreen && !$0.window.minimized }.map(\.window.id))
        let minimized = Set(records.values.filter { $0.window.minimized }.map(\.window.id))
        let result = hiddenApps.reconcile(onScreen: visible, now: ProcessInfo.processInfo.systemUptime,
                                          present: Set(records.keys), minimized: minimized)
        // A new independent window must not stay hidden behind a group.
        let owned = hiddenIDs
        hiddenWindowCounts = hiddenWindowCounts.filter { owned.contains($0.key) }
        let release = hiddenWindowCounts.compactMap { id, count -> String? in
            guard let row = records[id] else { return id }
            return row.appWindowCount > count || row.window.minimized ? id : nil
        }
        restoreTabs(Set(release))
        return result
    }

    /// Each app has its own queue, so a busy one only delays itself and never
    /// the pointer. A request that times out stays in the app's queue and
    /// still takes effect, in order, when the app responds again.
    func send(_ frames: [String: CGRect], from current: [String: CGRect]) {
        revision &+= 1
        let height = primaryHeight
        for (id, frame) in frames {
            guard WindowGeometry.valid(frame), let row = records[id],
                  row.window.onScreen, !row.window.minimized else { continue }
            let pid = row.window.pid
            let queue = queues[pid] ?? LiveFrameWriter.makeQueue()
            queues[pid] = queue
            let writer = writers[id] ?? LiveFrameWriter(initial: current[id].map {
                WindowGeometry.flip($0, primaryHeight: height)
            }, on: queue) { before, target in
                AXReader.withoutAnimation(pid) {
                    FrameWrite.steps(from: before, to: target).reduce(true) { AXReader.write($1, to: row.element) && $0 }
                }
            }
            writers[id] = writer
            writer.submit(WindowGeometry.flip(frame, primaryHeight: height))
        }
    }

    func waitForArrivals() {
        for writer in writers.values { writer.waitForCompletion() }
        writers.removeAll(keepingCapacity: true)
        queues.removeAll(keepingCapacity: true)
    }

    @discardableResult
    func setFrame(_ frame: CGRect, for id: String) -> CGRect? {
        guard WindowGeometry.valid(frame), let row = records[id] else { return nil }
        revision &+= 1
        let height = primaryHeight
        let target = WindowGeometry.flip(frame, primaryHeight: height)
        return row.place(target).map { WindowGeometry.flip($0, primaryHeight: height) }
    }

    /// A native drag may still be unwinding in the other app at mouse-up.
    /// Only one write is in flight for the drop, independent of desktop scans.
    func placeForDrop(_ frame: CGRect, id: String) async -> CGRect? {
        guard WindowGeometry.valid(frame), let row = records[id], row.window.onScreen else { return nil }
        revision &+= 1
        let height = primaryHeight
        let target = WindowGeometry.flip(frame, primaryHeight: height)
        let actual = await Task.detached(priority: .userInitiated) { row.place(target) }.value
        guard !Task.isCancelled, let current = records[id], CFEqual(row.element, current.element) else { return nil }
        return actual.map { WindowGeometry.flip($0, primaryHeight: height) }
    }

    func raise(_ id: String, activate: Bool) {
        guard let row = records[id], row.window.onScreen || isRestoring(id) else { return }
        if activate {
            NSRunningApplication(processIdentifier: row.window.pid)?.activate(options: [])
            AXUIElementSetAttributeValue(row.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        AXUIElementPerformAction(row.element, kAXRaiseAction as CFString)
    }
}

// AX references are immutable handles. A scan builds new immutable records
// off the main thread and only publishes the array when complete.
private struct WindowRecord: @unchecked Sendable {
    let window: ManagedWindow
    let element: AXUIElement
    let number: CGWindowID?
    let rank: Int
    let appWindowCount: Int

    var offscreen: WindowRecord {
        guard window.onScreen else { return self }
        let copy = ManagedWindow(id: window.id, pid: window.pid, bundleID: window.bundleID, appName: window.appName,
                                 title: window.title, frame: window.frame, minimized: window.minimized,
                                 onScreen: false, tabTitles: window.tabTitles)
        return WindowRecord(window: copy, element: element, number: number, rank: .max, appWindowCount: appWindowCount)
    }

    func place(_ target: CGRect) -> CGRect? {
        guard let values = AXReader.read(element, attributes: AXReader.frameKeys + [kAXMinimizedAttribute, "AXFullScreen"]),
              values[2] as? Bool != true, values[3] as? Bool != true,
              let old = AXReader.frame(values) else { return nil }
        guard old != target else { return target }
        var size = target.size
        var position = target.origin
        guard let sizeValue = AXValueCreate(.cgSize, &size),
              let positionValue = AXValueCreate(.cgPoint, &position) else { return nil }
        return AXReader.withoutAnimation(window.pid) {
            let resized = old.size != size &&
                AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue) == .success
            // A resize can move the origin. Moving between displays may in turn
            // remove a size constraint imposed by the old screen.
            let positioned = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, positionValue)
            guard resized || positioned == .success else { return nil }
            guard let actual = AXReader.frame(element) else { return nil }
            if actual != target {
                // A window can keep its former height even when its origin didn't
                // change. A successful size change can also leave the origin stale.
                if actual.size != size {
                    AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue)
                }
                AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, positionValue)
                return AXReader.frame(element)
            }
            return actual
        }
    }
}

/// Tab titles are optional hints. Limit the time spent walking AX children
/// across an entire scan, and preserve the last complete list on timeout.
struct TabScanBudget {
    var remaining: Duration = .milliseconds(120)

    mutating func read(previous: [String], titles: (ContinuousClock.Instant) -> [String]?) -> [String] {
        guard remaining > .zero else { return previous }
        let start = ContinuousClock.now
        defer { remaining -= start.duration(to: .now) }
        return titles(start + min(remaining, .milliseconds(50))) ?? previous
    }
}

private struct WindowScan: Sendable {
    struct Result: Sendable {
        var records = [WindowRecord]()
        var withdrawn = [ManagedWindow]()
    }

    struct App: Sendable {
        let pid: pid_t
        let bundleID: String
        let name: String
        let hidden: Bool
    }
    let apps: [App]
    let primaryHeight: CGFloat
    let previous: [pid_t: [WindowRecord]]
    let trackedPIDs: Set<pid_t>
    let transitioning: Set<String>
    let grouped: [pid_t: [GroupWindowIdentity]]

    func read() -> Result {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        guard let rows = rows as? [[String: Any]] else {
            return Result(records: previous.values.flatMap { $0 },
                          withdrawn: grouped.values.flatMap { $0 }.compactMap(\.previous).filter(\.withdrawn))
        }
        var order = WindowOrder(rows)
        var inventory = WindowInventory()
        var records: [WindowRecord] = []
        var withdrawn = [ManagedWindow]()
        var tabBudget = TabScanBudget()
        for app in apps {
            var known = previous[app.pid]?.filter { $0.window.bundleID == app.bundleID } ?? []
            if app.hidden { known = known.map(\.offscreen) }
            // NSWorkspace's hidden state may trail the Quartz snapshot by a run loop.
            let appVisible = !app.hidden && order.hasWindows(for: app.pid)
            let members = grouped[app.pid]?.filter { $0.bundleID == app.bundleID } ?? []
            let member = members.count == 1 ? members.first : nil
            guard !known.isEmpty || appVisible || member != nil else { continue }
            let target = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(target, 0.05)
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(target, kAXWindowsAttribute as CFString, &raw) == .success,
                  let elements = raw as? [AXUIElement] else {
                records.append(contentsOf: known)
                if let last = member?.previous, last.withdrawn { withdrawn.append(last) }
                continue
            }
            // Keep real handles while Meld owns the hide. Once the app
            // unhides its main window can still be absent from AX.
            if app.hidden && elements.isEmpty && !known.isEmpty {
                records.append(contentsOf: known)
                continue
            }
            let start = records.count
            var explicitlyUnavailable = false
            let windows = elements.map { element in
                (element, known.first(where: { CFEqual(element, $0.element) }))
            }
            // Claim known numbers before matching new windows at the same frame.
            for (element, old) in windows.sorted(by: { $0.1?.number != nil && $1.1?.number == nil }) {
                AXUIElementSetMessagingTimeout(element, 0.05)
                guard let values = AXReader.read(element, attributes: AXReader.windowKeys),
                      let bounds = AXReader.frame(values) else {
                    if let old { records.append(old) }
                    continue
                }
                let minimized = values[5] as? Bool == true
                if let member, old?.window.id == member.id || elements.count == 1 {
                    explicitlyUnavailable = explicitlyUnavailable || minimized || values[3] as? Bool == true
                }
                let hidden = minimized || !appVisible
                let returning = old.map { transitioning.contains($0.window.id) } ?? false
                guard ManagedWindow.accepts(subrole: values[2] as? String, known: old != nil,
                                            temporarilyHidden: hidden || returning),
                      values[3] as? Bool != true, values[4] as? Bool != true,
                      old != nil || AXReader.canArrange(element) else { continue }
                let title = values[6] as? String ?? ""
                let single = returning && windows.count == 1 && known.count == 1
                let visible = hidden ? nil : order.take(pid: app.pid, bounds: bounds, number: old?.number,
                                                        returningSingleWindow: single)
                let number = visible?.number ?? old?.number
                let id = ManagedWindow.identifier(pid: app.pid, number: number, previous: old?.window.id)
                var tabTitles = [String]()
                if visible != nil, trackedPIDs.contains(app.pid) {
                    tabTitles = tabBudget.read(previous: old?.window.tabTitles ?? []) {
                        AXReader.tabTitles(element, until: $0)
                    }
                }
                let window = ManagedWindow(id: id, pid: app.pid, bundleID: app.bundleID, appName: app.name,
                                           title: title, frame: WindowGeometry.flip(bounds, primaryHeight: primaryHeight),
                                           minimized: minimized, onScreen: visible != nil, tabTitles: tabTitles)
                records.append(WindowRecord(window: window, element: element, number: number, rank: visible?.rank ?? .max,
                                            appWindowCount: elements.count))
            }
            // Check after scanning: some apps leave dialogs or auxiliary
            // windows in the list even when the actual main window is gone.
            guard let member, !explicitlyUnavailable else { continue }
            let current = records[start...]
            let original = current.first { $0.window.id == member.id }
            if let prior = known.first(where: { $0.window.id == member.id }),
               current.contains(where: { $0.window.onScreen && $0.window.id != member.id &&
                   CFEqual(prior.element, $0.element) }) { continue }
            let waiting = !appVisible && member.previous?.withdrawn == true
            guard original == nil || (waiting && !app.hidden && original?.window.minimized == false),
                  let tab = member.withdrawnWindow(appName: app.name, bundle: app.bundleID,
                                                   inventory: &inventory, primaryHeight: primaryHeight) else { continue }
            if let index = current.firstIndex(where: { $0.window.id == member.id }) {
                records.remove(at: index)
            }
            withdrawn.append(tab)
        }
        return Result(records: records.sorted(by: { $0.rank < $1.rank }), withdrawn: withdrawn)
    }
}

private enum AXReader {
    static let frameKeys = [kAXPositionAttribute, kAXSizeAttribute]
    static let windowKeys = frameKeys + [kAXSubroleAttribute, "AXFullScreen", kAXModalAttribute,
                                         kAXMinimizedAttribute, kAXTitleAttribute]

    static func read(_ element: AXUIElement, attributes: [String]) -> [AnyObject]? {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &raw) == .success,
              let values = raw as? [AnyObject], values.count == attributes.count else { return nil }
        return values
    }

    static func frame(_ values: [AnyObject]) -> CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard CFGetTypeID(values[0]) == AXValueGetTypeID(),
              CFGetTypeID(values[1]) == AXValueGetTypeID(),
              AXValueGetValue(values[0] as! AXValue, .cgPoint, &point),
              AXValueGetValue(values[1] as! AXValue, .cgSize, &size) else { return nil }
        let rect = CGRect(origin: point, size: size)
        return WindowGeometry.valid(rect) ? rect : nil
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let values = read(element, attributes: frameKeys) else { return nil }
        return frame(values)
    }

    /// Some assistive tools put an app in a mode in which it animates every
    /// frame it is given. The next request then starts from a frame halfway,
    /// and the window ends up in the wrong size. Pause that mode meanwhile.
    static func withoutAnimation<T>(_ pid: pid_t, _ place: () -> T) -> T {
        let app = AXUIElementCreateApplication(pid), mode = "AXEnhancedUserInterface" as CFString
        AXUIElementSetMessagingTimeout(app, 0.05)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, mode, &value) == .success, value as? Bool == true else { return place() }
        AXUIElementSetAttributeValue(app, mode, kCFBooleanFalse)
        defer { AXUIElementSetAttributeValue(app, mode, kCFBooleanTrue) }
        return place()
    }

    static func write(_ step: FrameWrite, to element: AXUIElement) -> Bool {
        let value: AXValue?
        let key: String
        switch step {
        case .move(var origin): (value, key) = (AXValueCreate(.cgPoint, &origin), kAXPositionAttribute)
        case .resize(var size): (value, key) = (AXValueCreate(.cgSize, &size), kAXSizeAttribute)
        }
        guard let value else { return false }
        return AXUIElementSetAttributeValue(element, key as CFString, value) == .success
    }

    static func tabTitles(_ element: AXUIElement, until deadline: ContinuousClock.Instant) -> [String]? {
        func children(_ parent: AXUIElement, limit: Int) -> [AXUIElement]? {
            guard .now < deadline else { return nil }
            var raw: CFArray?
            let status = AXUIElementCopyAttributeValues(parent, kAXChildrenAttribute as CFString, 0, limit, &raw)
            guard status != .cannotComplete else { return nil }
            return raw as? [AXUIElement] ?? []
        }
        guard let groupCandidates = children(element, limit: 24) else { return nil }
        for child in groupCandidates {
            guard .now < deadline else { return nil }
            AXUIElementSetMessagingTimeout(child, 0.03)
            var role: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &role)
            guard status != .cannotComplete else { return nil }
            guard role as? String == kAXTabGroupRole else { continue }
            guard let tabs = children(child, limit: 64) else { return nil }
            var titles = [String]()
            for tab in tabs {
                guard .now < deadline else { return nil }
                AXUIElementSetMessagingTimeout(tab, 0.03)
                guard let values = read(tab, attributes: [kAXRoleAttribute, kAXTitleAttribute]) else { return nil }
                guard values[0] as? String == kAXRadioButtonRole,
                      let title = values[1] as? String, !title.isEmpty else { continue }
                titles.append(title)
            }
            if titles.count > 1 { return titles }
        }
        return []
    }

    static func exclusiveWindowCount(_ rows: [WindowRecord], pid: pid_t) -> Int? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw) == .success,
              let windows = raw as? [AXUIElement],
              rows.allSatisfy({ row in windows.contains { CFEqual($0, row.element) } }) else { return nil }
        let deadline = ContinuousClock.now + .milliseconds(55)
        var native = [String]()
        if windows.count != rows.count {
            guard rows.count == 1, let first = rows.first,
                  let tabs = tabTitles(first.element, until: deadline), tabs.count == windows.count else { return nil }
            native = tabs
        }
        var titles = [String]()
        for window in windows {
            guard ContinuousClock.now < deadline else { return nil }
            AXUIElementSetMessagingTimeout(window, 0.04)
            guard let values = read(window, attributes: [kAXMinimizedAttribute, kAXTitleAttribute, kAXModalAttribute, "AXFullScreen"]),
                  values[0] as? Bool == false, values[2] as? Bool != true, values[3] as? Bool != true else { return nil }
            titles.append(values[1] as? String ?? "")
        }
        guard BackgroundWindows.coversApplication(requested: rows.count, total: windows.count,
                                                   nativeTabs: native, titles: titles) else { return nil }
        return windows.count
    }

    static func canArrange(_ element: AXUIElement) -> Bool {
        frameKeys.allSatisfy { key in
            var settable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(element, key as CFString, &settable) == .success && settable.boolValue
        }
    }
}
