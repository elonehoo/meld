import AppKit
import ApplicationServices
import MeldCore

/// MELD_CHECK_MISSION_CONTROL=1 ./script/check_windows.sh
/// Check the actual windows available to Mission Control without opening it.
@main @MainActor
enum MissionControlCheck {
    struct Failure: Error, CustomStringConvertible { let description: String }

    // Retain the original handles independently of Meld's scans. An app
    // disappearing from the screen alone cannot prove how it was hidden.
    struct Fixture {
        let id: String
        let number: CGWindowID
        let element: AXUIElement

        init(_ window: ManagedWindow, number: CGWindowID?) throws {
            var raw: CFTypeRef?
            let app = AXUIElementCreateApplication(window.pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            guard let number,
                  AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw) == .success,
                  let windows = raw as? [AXUIElement],
                  let match = windows.first(where: { candidate in
                      var title: CFTypeRef?
                      return AXUIElementCopyAttributeValue(candidate, kAXTitleAttribute as CFString, &title) == .success &&
                          title as? String == window.title
                  }) else { throw Failure(description: "Missing fixture window handle") }
            id = window.id
            self.number = number
            element = match
            AXUIElementSetMessagingTimeout(match, 0.3)
        }

        var minimized: Bool? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &value) == .success else { return nil }
            return value as? Bool
        }
    }

    static func main() {
        do { try run() }
        catch { print("Mission Control check failed: \(error)"); exit(1) }
    }

    static func run() throws {
        guard WindowAccess.trusted else { throw Failure(description: "Terminal lacks Accessibility access") }
        NSApplication.shared.setActivationPolicy(.accessory)
        let previous = NSWorkspace.shared.frontmostApplication
        defer { previous?.activate(options: []) }
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        var children = [Process]()
        defer { for child in children where child.isRunning { child.terminate() } }
        for index in 1...2 {
            let child = Process()
            child.executableURL = root.appendingPathComponent("Fixture\(index).app/Contents/MacOS/Fixture")
            child.arguments = [String(index)]
            try child.run()
            children.append(child)
        }
        let pids = Set(children.map(\.processIdentifier))
        let suite = "Meld.MissionControl.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MeldStore(defaults: defaults)
        store.displays = Display.current()
        guard let screen = store.displays.first else { throw Failure(description: "No display") }
        store.selected = screen.id
        store.desktops = [:]
        store.windows = []
        store.options.excluded = Set(NSWorkspace.shared.runningApplications
            .filter { !pids.contains($0.processIdentifier) }.compactMap(\.bundleIdentifier))
        func setMode(_ enabled: Bool) {
            var options = store.options
            options.singleWindowInMissionControl = enabled
            store.updateOptions(options)
        }
        store.authorized = true
        defer { store.stop() }

        // Allow asynchronous app activation and require three stable scans.
        var diagnostics = ""
        func expect(_ label: String, _ ready: () -> Bool) throws {
            diagnostics = ""
            let deadline = ProcessInfo.processInfo.systemUptime + 3
            var matches = 0
            repeat {
                if !store.stopped { store.refresh() }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.09))
                matches = ready() ? matches + 1 : 0
                if matches == 3 { print("✓ \(label)"); return }
            } while ProcessInfo.processInfo.systemUptime < deadline
            throw Failure(description: label + diagnostics)
        }

        var candidates: [ManagedWindow] { store.items.filter { pids.contains($0.pid) } }
        try expect("Both fixtures have opened all three windows") { candidates.count == 3 }
        let windows = candidates.sorted { $0.bundleID == $1.bundleID ? $0.id < $1.id : $0.bundleID < $1.bundleID }
        let fixtures = try windows.map { try Fixture($0, number: store.access.number(for: $0.id)) }
        let ids = fixtures.map(\.id)
        let a = ids[0], b = ids[1], c = ids[2]
        guard let firstApp = NSRunningApplication(processIdentifier: windows[0].pid),
              let secondApp = NSRunningApplication(processIdentifier: windows[1].pid),
              windows[1].pid == windows[2].pid else { throw Failure(description: "Unexpected app identities") }
        let originals = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.frame) })

        func matches(_ frames: [String: CGRect], hidden: Set<String> = [], minimized: Set<String> = []) -> Bool {
            guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                        kCGNullWindowID) as? [[String: Any]] else { return false }
            var actual = [String: CGRect]()
            for row in rows {
                guard let pid = row[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                      let number = row[kCGWindowNumber as String] as? CGWindowID,
                      let fixture = fixtures.first(where: { $0.number == number }),
                      let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: bounds) else { continue }
                actual[fixture.id] = WindowGeometry.flip(frame, primaryHeight: screen.frame.maxY)
            }
            let flags = fixtures.map(\.minimized)
            let hiddenApps = [firstApp.isHidden, secondApp.isHidden]
            diagnostics = "\nExpected \(frames), observed \(actual), AXMinimized \(flags)" +
                ", hidden apps \(hiddenApps), hidden tabs \(store.access.hiddenIDs)"
            return actual == frames && store.access.hiddenIDs == hidden &&
                hiddenApps == [hidden.contains(a), hidden.contains(b)] &&
                zip(ids, flags).allSatisfy { id, flag in flag == minimized.contains(id) }
        }

        func grouped(_ active: String, hidden: Set<String> = [], minimized: Set<String> = [],
                     split: Bool = false) -> Bool {
            let current = store.state.group(containing: a)
            let plan = store.arrangement.plans[screen.id]
            let tabs = current.flatMap { store.overlays.groups[$0.id]?.header.displayedTabOrder }
            let focused = store.access.focusedID()
            diagnostics = "\nSelected \(current?.active ?? "none"), focused \(focused ?? "none"), tabs \(tabs ?? [])"
            let panes: Set<String> = split ? [a, b] : [active]
            guard let plan, Set(plan.active) == panes, current?.active == active, focused == active,
                  tabs == ids.filter({ !minimized.contains($0) }) else { return false }
            let expected = plan.targets.filter { !hidden.contains($0.key) && !minimized.contains($0.key) }
            guard Set(expected.keys) == Set(ids).subtracting(hidden).subtracting(minimized),
                  matches(expected, hidden: hidden, minimized: minimized) else { return false }
            if !split { return expected.values.allSatisfy { $0 == expected[active] } }
            guard let left = expected[a], let right = expected[b] else { return false }
            return !left.intersects(right) && left.midY == right.midY && expected[c] == right
        }

        func dissolved() -> Bool {
            store.state.groups.isEmpty && store.overlays.groups.isEmpty && candidates.count == 3 && matches(originals)
        }

        guard store.mergeWindows(ids), let group = store.state.groupID(for: a) else {
            throw Failure(description: "Could not merge the three fixtures")
        }
        try expect("Default mode keeps all three windows visible") { grouped(a) }
        setMode(true)
        try expect("Hide both background windows together without minimizing them") { grouped(a, hidden: [b, c]) }
        for _ in ids { store.switchTab(step: 1, in: group) }
        try expect("Rapid switching keeps the last selection") { grouped(a, hidden: [b, c]) }
        store.switchTab(step: 1, in: group)
        try expect("Selecting b hides a and keeps both sibling windows on screen") { grouped(b, hidden: [a]) }
        store.switchTab(step: 1, in: group)
        try expect("Selecting c switches focus within the same app") { grouped(c, hidden: [a]) }
        store.switchTab(step: -1, in: group)
        try expect("Switching back to b preserves the stack") { grouped(b, hidden: [a]) }
        store.toggleSplit(group)
        try expect("Split view shows both apps and stacks c behind b") { grouped(b, split: true) }
        store.toggleSplit(group)
        try expect("Closing split view hides the first app again") { grouped(b, hidden: [a]) }

        // Simulate restoring the app through the Dock, without selecting a tab in Meld.
        guard firstApp.unhide() else { throw Failure(description: "External unhide failed") }
        firstApp.activate(options: [])
        try expect("Unhiding the background app selects its tab") { grouped(a, hidden: [b, c]) }
        setMode(false)
        try expect("Disabling the mode unhides all tabs in place") { grouped(a) }
        setMode(true)
        try expect("Re-enabling hides the background app again") { grouped(a, hidden: [b, c]) }
        store.dissolveAll()
        try expect("Dissolving unhides both windows at their original positions", dissolved)

        guard store.mergeWindows(ids) else { throw Failure(description: "Cannot merge restored windows") }
        try expect("Regrouping hides the background app") { grouped(a, hidden: [b, c]) }
        store.detach(a)
        try expect("Detaching the selected window reveals both remaining siblings") {
            guard let target = store.arrangement.plans[screen.id]?.targets[b] else { return false }
            return store.state.group(containing: b)?.active == b && matches([a: originals[a]!, b: target, c: target])
        }
        store.dissolveAll()
        try expect("All windows restored after detaching", dissolved)

        guard store.mergeWindows([a, b]) else { throw Failure(description: "Cannot merge two fixtures") }
        try expect("An independent sibling prevents hiding its app and stays in place") {
            guard let target = store.arrangement.plans[screen.id]?.targets[a] else { return false }
            return store.state.groupID(for: c) == nil && matches([a: target, b: target, c: originals[c]!])
        }
        setMode(false)
        store.attachWindow(c, to: a, activate: true)
        try expect("All three tabs are available before manual minimization") { grouped(c) }
        store.select(a, activate: true)
        try expect("The first app is selected before minimizing c") { grouped(a) }
        guard AXUIElementSetAttributeValue(fixtures[2].element, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success else {
            throw Failure(description: "Manual minimize failed")
        }
        try expect("User-minimized c stays out of the tab strip") { grouped(a, minimized: [c]) }
        setMode(true)
        try expect("A user-minimized sibling prevents hiding the second app") { grouped(a, minimized: [c]) }
        setMode(false)
        try expect("Disabling the mode leaves c minimized") { grouped(a, minimized: [c]) }
        setMode(true)
        store.select(b, activate: true)
        try expect("Selecting b hides only a and leaves c minimized") { grouped(b, hidden: [a], minimized: [c]) }
        store.stop()
        try expect("Quitting unhides a, restores b and leaves c minimized") {
            store.overlays.groups.isEmpty && matches(originals.filter { $0.key != c }, minimized: [c])
        }
    }
}
