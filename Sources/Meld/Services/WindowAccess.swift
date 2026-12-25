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

    // AppKit can temporarily report AXDialog while an app is hidden or its
    // window minimized. Only retain windows verified before they disappeared.
    static func accepts(subrole: String?, known: Bool, temporarilyHidden: Bool) -> Bool {
        subrole == kAXStandardWindowSubrole || (known && temporarilyHidden && subrole == kAXDialogSubrole)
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

    // AXWindow is also returned over some empty content views. Require a
    // recognisable left-hand button cluster and stay within its vertical band.
    // These coordinates are all in the AX (top-left origin) space.
    static func inTitleBand(_ point: CGPoint, window: CGRect, close: CGRect, zoom: CGRect) -> Bool {
        guard window.contains(close), window.contains(zoom), window.contains(point),
              (8...24).contains(close.height), (8...24).contains(zoom.height),
              abs(close.midY - zoom.midY) <= 2, close.minX - window.minX <= 42,
              close.maxX < zoom.minX, zoom.maxX - window.minX <= 128,
              (8...36).contains(close.midY - window.minY) else { return false }
        return point.x > zoom.maxX + 6 && point.x < window.maxX - 8 &&
            point.y > window.minY + 4 && abs(point.y - close.midY) <= close.height / 2 + 2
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

    mutating func take(pid: pid_t, bounds: CGRect, number: CGWindowID?) -> Entry? {
        guard let index = entries[pid]?.firstIndex(where: { entry in
            if let number { return entry.number == number }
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
    private var refreshing = false
    private var revision = 0
    private var writers: [String: LiveFrameWriter] = [:]
    private var queues: [pid_t: DispatchQueue] = [:]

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

    private func snapshot(excluding: Set<String>) -> WindowScan {
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> WindowScan.App? in
            guard app.activationPolicy == .regular, !app.isTerminated, app.isFinishedLaunching,
                  app.processIdentifier != getpid(), let bundleID = app.bundleIdentifier,
                  !excluding.contains(bundleID) else { return nil }
            return .init(pid: app.processIdentifier, bundleID: bundleID,
                         name: app.localizedName ?? bundleID, hidden: app.isHidden)
        }
        return WindowScan(apps: apps, primaryHeight: primaryHeight,
                          previous: Dictionary(grouping: records.values, by: { $0.window.pid }))
    }

    private func update(_ rows: [WindowRecord]) -> [ManagedWindow] {
        records = Dictionary(rows.map { ($0.window.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return rows.map(\.window).filter { seen.insert($0.id).inserted }
    }

    func scan(excluding: Set<String>) -> [ManagedWindow] {
        revision &+= 1
        guard Self.trusted else { return update([]) }
        return update(snapshot(excluding: excluding).read())
    }

    /// Use for polling. Ignore a slow scan if an explicit action superseded it.
    func refresh(excluding: Set<String>, completion: @escaping @MainActor ([ManagedWindow]) -> Void) {
        guard !refreshing else { return }
        guard Self.trusted else { completion(update([])); return }
        refreshing = true
        let request = snapshot(excluding: excluding)
        let current = revision
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let rows = request.read()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshing = false
                guard current == self.revision else { return }
                completion(self.update(Self.trusted ? rows : []))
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

    /// Only accept a hit on the window itself. Never climb from a toolbar,
    /// text field, tab, title text, or traffic-light button to its owner.
    func titleBarWindow(at point: CGPoint) -> String? {
        guard point.x.isFinite, point.y.isFinite, !records.isEmpty else { return nil }
        let location = CGPoint(x: point.x, y: primaryHeight - point.y)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(location.x),
                                               Float(location.y), &hit) == .success, let hit,
              let row = records.values.first(where: { $0.window.onScreen && CFEqual($0.element, hit) }) else {
            return nil
        }
        let keys = AXReader.frameKeys + [kAXRoleAttribute, kAXSubroleAttribute, kAXMinimizedAttribute,
                                        "AXFullScreen", kAXModalAttribute, kAXCloseButtonAttribute, kAXZoomButtonAttribute]
        guard let values = AXReader.read(row.element, attributes: keys),
              values[2] as? String == kAXWindowRole, values[3] as? String == kAXStandardWindowSubrole,
              values[4] as? Bool != true, values[5] as? Bool != true, values[6] as? Bool != true,
              let frame = AXReader.frame(values),
              let close = AXReader.buttonFrame(values[7]), let zoom = AXReader.buttonFrame(values[8]),
              WindowGeometry.inTitleBand(location, window: frame, close: close, zoom: zoom) else { return nil }
        return row.window.id
    }

    func currentFrame(_ id: String) -> CGRect? {
        guard let row = records[id], let rect = AXReader.frame(row.element) else { return nil }
        return WindowGeometry.flip(rect, primaryHeight: primaryHeight)
    }

    /// Read the dragged window's published bounds from WindowServer. A busy
    /// application can block a synchronous Accessibility read for a full drag
    /// frame. Use AX on release, or if no verified window number is available.
    func liveFrame(_ id: String) -> CGRect? {
        guard let row = records[id], let number = row.number,
              let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]],
              let entry = rows.first, entry[kCGWindowNumber as String] as? CGWindowID == number,
              entry[kCGWindowOwnerPID as String] as? pid_t == row.window.pid,
              let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds), WindowGeometry.valid(rect) else {
            return currentFrame(id)
        }
        return WindowGeometry.flip(rect, primaryHeight: primaryHeight)
    }

    func number(for id: String) -> CGWindowID? {
        guard let record = records[id], record.window.onScreen else { return nil }
        return record.number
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
        guard WindowGeometry.valid(frame), let row = records[id],
              let values = AXReader.read(row.element, attributes: AXReader.frameKeys + [kAXMinimizedAttribute, "AXFullScreen"]),
              values[2] as? Bool != true, values[3] as? Bool != true,
              let old = AXReader.frame(values) else { return nil }
        let target = WindowGeometry.flip(frame, primaryHeight: primaryHeight)
        guard old != target else { return frame }
        revision &+= 1
        var size = target.size
        var position = target.origin
        guard let sizeValue = AXValueCreate(.cgSize, &size),
              let positionValue = AXValueCreate(.cgPoint, &position) else { return nil }
        return AXReader.withoutAnimation(row.window.pid) {
            let resized = old.size != size &&
                AXUIElementSetAttributeValue(row.element, kAXSizeAttribute as CFString, sizeValue) == .success
            // A resize can move the origin. Moving between displays may in turn
            // remove a size constraint imposed by the old screen.
            let positioned = AXUIElementSetAttributeValue(row.element, kAXPositionAttribute as CFString, positionValue)
            guard resized || positioned == .success else { return nil }
            guard let actual = AXReader.frame(row.element) else { return nil }
            if actual != target {
                // A window can keep its former height even when its origin didn't
                // change. A successful size change can also leave the origin stale.
                if actual.size != size {
                    AXUIElementSetAttributeValue(row.element, kAXSizeAttribute as CFString, sizeValue)
                }
                AXUIElementSetAttributeValue(row.element, kAXPositionAttribute as CFString, positionValue)
                return currentFrame(id)
            }
            return WindowGeometry.flip(actual, primaryHeight: primaryHeight)
        }
    }

    func raise(_ id: String, activate: Bool) {
        guard let row = records[id], row.window.onScreen else { return }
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
}

private struct WindowScan: Sendable {
    struct App: Sendable {
        let pid: pid_t
        let bundleID: String
        let name: String
        let hidden: Bool
    }
    let apps: [App]
    let primaryHeight: CGFloat
    let previous: [pid_t: [WindowRecord]]

    func read() -> [WindowRecord] {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        guard let rows = rows as? [[String: Any]] else { return previous.values.flatMap { $0 } }
        var order = WindowOrder(rows)
        var records: [WindowRecord] = []
        for app in apps {
            let known = previous[app.pid] ?? []
            // NSWorkspace's hidden state may trail the Quartz snapshot by a run loop.
            let appVisible = !app.hidden && order.hasWindows(for: app.pid)
            guard !known.isEmpty || appVisible else { continue }
            let target = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(target, 0.05)
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(target, kAXWindowsAttribute as CFString, &raw) == .success,
                  let elements = raw as? [AXUIElement] else {
                records.append(contentsOf: known)
                continue
            }
            let windows = elements.map { element in
                (element, known.first(where: { CFEqual(element, $0.element) }))
            }
            // Claim known numbers before matching new windows at the same frame.
            for (element, old) in windows.sorted(by: { $0.1?.number != nil && $1.1?.number == nil }) {
                AXUIElementSetMessagingTimeout(element, 0.05)
                guard let values = AXReader.read(element, attributes: AXReader.windowKeys) else {
                    if let old { records.append(old) }
                    continue
                }
                let minimized = values[5] as? Bool == true
                let hidden = minimized || !appVisible
                guard let bounds = AXReader.frame(values),
                      ManagedWindow.accepts(subrole: values[2] as? String, known: old != nil, temporarilyHidden: hidden),
                      values[3] as? Bool != true, values[4] as? Bool != true,
                      old != nil || AXReader.canArrange(element) else { continue }
                let title = values[6] as? String ?? ""
                let visible = hidden ? nil : order.take(pid: app.pid, bounds: bounds, number: old?.number)
                let number = visible?.number ?? old?.number
                let id = old?.window.id ?? "\(app.pid):\(number.map(String.init) ?? UUID().uuidString)"
                let window = ManagedWindow(id: id, pid: app.pid, bundleID: app.bundleID, appName: app.name,
                                           title: title, frame: WindowGeometry.flip(bounds, primaryHeight: primaryHeight),
                                           minimized: minimized, onScreen: visible != nil)
                records.append(WindowRecord(window: window, element: element, number: number, rank: visible?.rank ?? .max))
            }
        }
        return records.sorted(by: { $0.rank < $1.rank })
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

    static func buttonFrame(_ raw: AnyObject) -> CGRect? {
        guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let element = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.05)
        guard let values = read(element, attributes: frameKeys + [kAXRoleAttribute]),
              values[2] as? String == kAXButtonRole else { return nil }
        return frame(values)
    }

    static func canArrange(_ element: AXUIElement) -> Bool {
        frameKeys.allSatisfy { key in
            var settable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(element, key as CFString, &settable) == .success && settable.boolValue
        }
    }
}
