import AppKit
import MeldCore
import ScreenCaptureKit

@main @MainActor
enum Live {
    struct Failure: Error { let description: String }

    /// Optional visual regression capture. Whitelist only the runner's own
    /// panel and its two child processes. Never include a desktop or audio.
    static func capture(_ name: String, panel: GroupPanel, children: [CGWindowID], pids: Set<pid_t>) throws {
        guard ProcessInfo.processInfo.environment["MELD_CHECK_CAPTURE"] == "1",
              CGPreflightScreenCaptureAccess(), let screen = NSScreen.screens.first else { return }
        let frame = panel.frame
        guard let bar = panel.header.window else { throw Failure(description: "Missing tab bar") }
        let ownIDs = [CGWindowID(panel.windowNumber), CGWindowID(bar.windowNumber)]
        var saved = false
        let task = Task {
            let shareable = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let included = shareable.windows.filter { window in
                guard let pid = window.owningApplication?.processID else { return false }
                return pid == getpid() && ownIDs.contains(window.windowID) ||
                    pids.contains(pid) && children.contains(window.windowID)
            }
            guard included.count == children.count + ownIDs.count,
                  let display = shareable.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { return }
            let filter = SCContentFilter(display: display, including: included)
            let config = SCStreamConfiguration()
            config.sourceRect = WindowGeometry.flip(frame, primaryHeight: screen.frame.maxY)
            config.width = Int(frame.width)
            config.height = Int(frame.height)
            config.showsCursor = false
            config.capturesAudio = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            try data?.write(to: URL(fileURLWithPath: ".build/check-\(name).png"))
            saved = data != nil
        }
        for _ in 0..<35 where !saved { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04)) }
        if !saved { task.cancel(); throw Failure(description: "Could not capture fixture windows") }
    }

    static func main() {
        do { try check() }
        catch {
            print("Meld check failed: \(error)")
            exit(1)
        }
    }

    static func check() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard WindowAccess.trusted else { throw Failure(description: "Terminal lacks Accessibility permission") }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let benchmark = ProcessInfo.processInfo.environment["MELD_CHECK_PERFORMANCE"] == "1"
        let stall = Pipe(), resumed = Pipe()
        var fixtures = [Process]()
        defer { for p in fixtures where p.isRunning { p.terminate() } }
        func launch(_ index: Int, title: String? = nil) throws {
            let process = Process()
            process.executableURL = directory.appendingPathComponent("Fixture\(index).app/Contents/MacOS/Fixture")
            let slow = benchmark && index == 2
            if slow { process.standardInput = stall; process.standardOutput = resumed }
            process.arguments = [String(index), slow ? "0.03" : "0"] + (title.map { [$0] } ?? [])
            try process.run()
            fixtures.append(process)
        }
        try launch(1)
        try launch(2)
        let pids = Set(fixtures.map(\.processIdentifier))
        let suite = "Meld.Check.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MeldStore(defaults: defaults)
        store.displays = Display.current()
        guard let main = store.displays.first else { throw Failure(description: "No display") }
        store.selected = main.id
        store.desktops = [:]
        store.windows = []
        store.authorized = true
        defer { store.stop() }

        func require(_ value: Bool, _ text: String) throws {
            guard value else { throw Failure(description: text) }
            print("✓ \(text)")
        }
        func readFixtures() -> [ManagedWindow] {
            let excluded = NSWorkspace.shared.runningApplications.filter {
                !pids.contains($0.processIdentifier)
            }.compactMap(\.bundleIdentifier)
            // Apply the same exclusions to observer-driven refreshes.
            store.options.excluded = Set(excluded)
            return store.access.scan(excluding: store.options.excluded).filter { pids.contains($0.pid) && $0.onScreen }
        }
        var windows = [ManagedWindow]()
        for _ in 0..<30 {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            windows = readFixtures()
            if windows.count == 3 { break }
        }
        try require(windows.count == 3 && Set(windows.map(\.pid)) == pids, "Three windows owned by both test processes")
        store.windows = windows
        let originals = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.frame) })
        let first = windows[0].id
        let other = windows.first { $0.pid != windows[0].pid }!.id
        let untouched = windows.first { $0.id != first && $0.id != other }!.id
        func matchesPlan() -> Bool {
            guard let plan = store.arrangement.plans[main.id], !plan.targets.isEmpty else { return false }
            return plan.targets.allSatisfy { id, rect in store.access.currentFrame(id) == rect }
        }
        func wait(_ seconds: Double = 0.4, every interval: Double = 0.002, until ready: () -> Bool) -> Bool {
            let deadline = Date(timeIntervalSinceNow: seconds)
            repeat {
                if ready() { return true }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: interval))
            } while Date() < deadline
            return false
        }
        func outOfSight(_ ids: String...) -> Bool {
            wait {
                ids.allSatisfy { id in
                    guard let frame = store.access.currentFrame(id) else { return false }
                    let visible = main.frame.intersection(frame)
                    return visible.isNull || visible.width <= 1 && visible.height <= 40
                }
            }
        }
        func stage() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && $0.alphaValue > 0 && $0.frame == main.frame && $0.ignoresMouseEvents }
        }
        func panelCoversOnlyBackground(_ panel: GroupPanel, ids: [String], hidden: [String] = []) -> Bool {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            let numbers = (rows as? [[String: Any]])?.compactMap { $0[kCGWindowNumber as String] as? CGWindowID } ?? []
            guard let panelIndex = numbers.firstIndex(of: CGWindowID(panel.windowNumber)) else {
                print("Missing container in the window list")
                return false
            }
            let ranks = (ids + hidden).compactMap { store.access.number(for: $0) }.map { numbers.firstIndex(of: $0) ?? -1 }
            if ranks.prefix(ids.count).contains(where: { $0 >= panelIndex }) || ranks.dropFirst(ids.count).contains(where: { $0 <= panelIndex }) {
                print("Container rank \(panelIndex), visible then background fixture ranks \(ranks)")
            }
            return ids.allSatisfy {
                guard let id = store.access.number(for: $0), let index = numbers.firstIndex(of: id) else { return false }
                return index < panelIndex
            } && hidden.allSatisfy {
                guard let id = store.access.number(for: $0), let index = numbers.firstIndex(of: id) else { return false }
                return index > panelIndex
            }
        }
        try require(!store.mergeWindows([first, first]), "Do not merge one window with itself")
        try require(store.mergeWindows([first, other]) && wait(until: matchesPlan), "Merge the two selected apps directly")
        try require(store.access.currentFrame(untouched) == originals[untouched], "Unselected floating window stays in place")
        guard let node = store.state.groupID(for: first), let shell = store.overlays.groups[node] else {
            throw Failure(description: "No group panel")
        }
        try require(wait(1) { panelCoversOnlyBackground(shell, ids: [first], hidden: [other]) },
                    "Active window above the physical container, other app behind it")
        let origin = shell.frame
        try require(origin.width < main.usable.width && origin.contains(store.access.currentFrame(first)!),
                    "A new group wraps the selected app without maximizing")
        guard let bar = shell.header.window else { throw Failure(description: "Missing tab bar") }
        func receivesClick(_ window: Int, _ point: CGPoint) -> Bool {
            let actual = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
            if actual != window { print("Mismatch at \(point): wanted \(window), got \(actual)") }
            return actual == window
        }
        func headerAccessible() -> Bool {
            guard let group = store.arrangement.plans[main.id]?.groups[node], bar.frame == group.strip else { return false }
            let strip = group.strip
            let tabWidth = min(190, floor((strip.width - 158) / 2))
            return [strip.minX + 26 + tabWidth * 0.5, strip.minX + 26 + tabWidth * 1.5,
                    strip.maxX - 28].allSatisfy { x in
                [strip.minY + 6, strip.midY].allSatisfy { y in
                    receivesClick(bar.windowNumber, CGPoint(x: x, y: y))
                }
            }
        }
        let hit = shell.header.hitTest(CGPoint(x: 62, y: bar.frame.height / 2))
        try require(hit === shell.header &&
                    shell.shell.hitTest(CGPoint(x: 3, y: 8)) === shell.shell && headerAccessible(),
                    "Pointer hits the tab bar and bottom-left resize edge")
        func gripsReachable(_ inside: [String]) -> Bool {
            guard let group = store.arrangement.plans[main.id]?.groups[node] else { return false }
            let outer = group.outer, free = outer.insetBy(dx: GroupFrame.hold + 1, dy: GroupFrame.corner + 2)
            var handles = [outer.minX - 3, outer.minX + 2, outer.maxX - 2, outer.maxX + 3].map { CGPoint(x: $0, y: outer.midY) }
            handles += [outer.minY - 3, outer.minY + 2, outer.maxY - 2, outer.maxY + 3].map { CGPoint(x: outer.midX - 40, y: $0) }
            handles += [outer.minX + 8, outer.maxX - 8].flatMap { x in
                [outer.minY + 8, outer.maxY - 8].map { CGPoint(x: x, y: $0) }
            }
            if let divider = group.divider { handles += [1, 4, 8].map { CGPoint(x: divider.minX + $0, y: divider.midY) } }
            let own = Set(NSApp.windows.map(\.windowNumber)).subtracting([bar.windowNumber])
            func window(at point: CGPoint) -> Int { NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) }
            return handles.allSatisfy { own.contains(window(at: $0)) } && inside.allSatisfy { id in
                guard let pane = group.panes[id], let number = store.access.number(for: id) else { return false }
                return [max(free.minX, pane.minX + 1), pane.midX, min(free.maxX, pane.maxX - 1)].allSatisfy { x in
                    [free.minY, pane.midY, pane.maxY - 1].allSatisfy { window(at: CGPoint(x: x, y: $0)) == Int(number) }
                }
            }
        }
        try require(wait(1) { gripsReachable([first]) }, "The edges belong to Meld, everything between them to the app")
        let pacer = shell.header.dragPacer
        var samples = [Int]()
        for index in 0..<100 {
            pacer.request(in: shell.header) { samples.append(index) }
        }
        try require(samples == [0], "The initial drag event is handled without waiting for a refresh")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
        try require(samples == [0, 99], "One display tick uses the latest pointer sample from a burst")
        pacer.request(in: shell.header) { samples.append(100) }
        pacer.stop()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        try require(samples == [0, 99], "Mouse-up discards a queued intermediate frame")
        let moved = CGRect(x: main.usable.minX + 68, y: main.usable.minY + 52,
                           width: min(main.usable.width - 120, 960), height: min(main.usable.height - 120, 600))
        if benchmark {
            let base = CGRect(x: main.usable.minX + 56, y: main.usable.minY + 70,
                              width: min(main.usable.width - 230, 1740), height: min(main.usable.height - 230, 1860))
            shell.shell.resize?(base, true)
            func measure(_ name: String, hold: () -> Void, update: (Int, Bool) -> Void) throws {
                var times = [Double]()
                let ids = [first, other]
                try require(wait { ids.allSatisfy { store.access.liveFrame($0) == store.arrangement.plans[main.id]?.targets[$0] } },
                            "Both apps are back before the next drag")
                var places = ids.map { [store.access.liveFrame($0)!] }
                func observe() {
                    for (index, id) in ids.enumerated() {
                        if let now = store.access.liveFrame(id), places[index].last != now { places[index].append(now) }
                    }
                }
                let clock = ProcessInfo.processInfo
                hold()
                for step in 0..<100 {
                    let start = clock.systemUptime
                    let offset = step * 3 / 2
                    update(offset, false)
                    CATransaction.flush()
                    if step >= 10 { times.append((clock.systemUptime - start) * 1000) }
                    observe()
                    let remaining = 1.0 / 60 - (clock.systemUptime - start)
                    if remaining > 0 { RunLoop.main.run(until: Date(timeIntervalSinceNow: remaining)) }
                }
                let trips = places.map { $0.count - 1 }
                try require(stage() != nil, "The stand-in is on screen")
                let end = clock.systemUptime
                update(0, true)
                let release = (clock.systemUptime - end) * 1000
                times.sort()
                print(String(format: "PERF %@, %d inputs: median %.2f ms, p95 %.2f ms, peak %.2f ms, release %.2f ms",
                             name, times.count, times[times.count / 2], times[times.count * 95 / 100], times.last!, release))
                print("App windows moved during the drag: \(trips[0]) and \(trips[1]) times, the second app is slow")
                if trips != [1, 1] { print("Observed places: \(places)") }
                try require(trips == [1, 1] && shell.frame == base && matchesPlan(), "One trip out, one back and no drift after \(name)")
            }
            shell.header.hold?(true)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
            let press = ProcessInfo.processInfo.systemUptime
            shell.header.move?(CGPoint(x: 40, y: 0), false)
            let card = NSApp.windows.first { $0.frame == main.frame && $0.ignoresMouseEvents }?.contentView?.subviews.first
            let start = card?.frame.origin
            try require(card != nil && wait { card?.frame.origin != start }, "The stand-in follows the pointer")
            print(String(format: "PERF first step after %.0f ms", (ProcessInfo.processInfo.systemUptime - press) * 1000))
            shell.header.move?(.zero, true)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
            try measure("move", hold: { shell.header.hold?(true) }) { amount, finished in
                shell.header.move?(CGPoint(x: amount, y: amount), finished)
            }
            try measure("resize", hold: { shell.shell.hold?(true) }) { amount, finished in
                shell.shell.resize?(CGRect(x: base.minX, y: base.minY + CGFloat(amount),
                                           width: base.width - CGFloat(amount), height: base.height - CGFloat(amount)), finished)
            }
            // Drop the slow app's other window over the active app and tab strip.
            // Observe actual WindowServer frames without driving any Meld refresh.
            let companion = windows.first { $0.pid == fixtures[0].processIdentifier }!.id
            store.select(companion, activate: true)
            let target = GroupFrame.content(in: base)
            let strip = bar.frame
            let dropped = CGRect(x: base.minX + 30, y: base.midY.rounded(.up),
                                 width: floor(base.width / 2), height: floor(base.height / 2))
            let source = dropped.offsetBy(dx: 80, dy: -45)
            let point = CGPoint(x: dropped.minX + 60, y: dropped.maxY - 15)
            var candidate = WindowDrag(id: untouched, start: CGPoint(x: point.x + 80, y: point.y - 45), original: source)
            try require(store.access.setFrame(source, for: untouched) == source &&
                        store.access.setFrame(dropped, for: untouched) == dropped, "Move the floating window over the group")
            store.access.raise(untouched, activate: true)
            try require(wait(1, every: 0.01) {
                candidate.observe(point, frame: store.access.liveFrame(untouched))
                return candidate.moving && store.access.focusedID() == untouched
            }, "The dragged window is in front")
            try stall.fileHandleForWriting.write(contentsOf: Data([1]))
            try require(wait { store.access.currentFrame(untouched) == nil }, "The dragged app is unresponsive for two seconds")
            let clock = ProcessInfo.processInfo
            let release = clock.systemUptime
            store.monitor.merge(candidate, with: companion, on: main)
            let elapsed = clock.systemUptime - release
            print(String(format: "PERF drop handler %.2f ms", elapsed * 1000))
            try require(elapsed < 0.5, "The drop handler returns while the app is busy")
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5 - elapsed))
            let keptGroup = store.state.group(id: node)?.active == companion && shell.header.displayedTabOrder == [first, other] &&
                shell.frame == base && bar.frame == strip && store.access.liveFrame(companion) == target
            var aligned: TimeInterval?
            let joined = wait(3, every: 0.01) {
                guard store.access.liveFrame(untouched) == target else { return false }
                if aligned == nil { aligned = clock.systemUptime }
                return store.state.group(id: node)?.active == untouched && shell.header.displayedTabOrder == [first, other, untouched] &&
                    shell.frame == base && bar.frame == strip && store.access.focusedID() == untouched
            }
            let done = clock.systemUptime
            guard let wake = Double(String(decoding: resumed.fileHandleForReading.availableData, as: UTF8.self)) else {
                throw Failure(description: "Missing app wake time")
            }
            print(String(format: "PERF drop to alignment %.2f ms, wake to selection %.2f ms",
                         ((aligned ?? done) - release) * 1000, (done - wake) * 1000))
            try require(keptGroup, "Keep the original tabs, selection and frame while the new app is busy")
            try require(joined && done - wake <= 0.65, "Align and activate the new tab within 650 ms of recovery")

            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
            try require(store.access.setFrame(dropped, for: untouched) == dropped, "Simulate a late resize over the tab strip")
            try require(wait(0.6, every: 0.01) {
                store.access.liveFrame(untouched) == target && shell.frame == base && bar.frame == strip &&
                    store.state.group(id: node)?.active == untouched
            }, "Repair a late resize within 600 ms without moving the group")
            store.dissolveAll()
            try require(store.access.currentFrame(untouched) == source &&
                        [first, other].allSatisfy { store.access.currentFrame($0) == originals[$0] }, "Restore benchmark windows")
            return
        }
        shell.header.hold?(true)
        shell.header.hold?(false)
        try require(stage() == nil && shell.alphaValue == 1 && matchesPlan(), "A click on the frame leaves the apps alone")
        let sizes = [first, other].map { store.access.currentFrame($0)!.size }
        shell.shell.hold?(true)
        shell.shell.resize?(moved, false)
        try require(outOfSight(first, other) && wait { shell.alphaValue == 0 && bar.alphaValue == 0 } && store.resizing && stage() != nil,
                    "One window of Meld stands in for the whole group during a drag")
        for inset in 1...30 { shell.shell.resize?(moved.insetBy(dx: CGFloat(inset), dy: CGFloat(inset)), false) }
        try require(outOfSight(first, other) && [first, other].map { store.access.currentFrame($0)!.size } == sizes,
                    "Neither app is asked to draw before the pointer is released")
        shell.shell.resize?(moved, true)
        shell.shell.hold?(false)
        try require(matchesPlan() && shell.frame == moved && shell.alphaValue == 1 && bar.alphaValue == 1 &&
                    store.arrangement.away.isEmpty && wait { stage() == nil }, "Both apps return in their final frame")
        let delta = CGPoint(x: 18, y: 27)
        shell.header.move?(delta, false)
        shell.header.move?(delta, true)
        let adjusted = moved.offsetBy(dx: delta.x, dy: delta.y)
        try require(matchesPlan() && shell.frame == adjusted && !store.resizing, "Dragging the frame moves both apps")
        for i in 1...80 {
            let delta = CGFloat(i % 2 == 0 ? -1 : 1) * CGFloat(1 + i % 15)
            shell.header.move?(CGPoint(x: delta, y: -delta), false)
        }
        shell.header.move?(.zero, true)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
        try require(matchesPlan() && shell.frame == adjusted && bar.frame == store.arrangement.plans[main.id]?.groups[node]?.strip,
                    "Rapid reversals cannot overwrite the final position after release")
        try require(panelCoversOnlyBackground(shell, ids: [first], hidden: [other]) && headerAccessible(),
                    "Desktop hit testing follows the moved group")
        let target = store.access.currentFrame(first)!
        var taller = target
        taller.size.height += 16
        _ = store.access.setFrame(taller, for: first)
        try require(store.access.currentFrame(first) == taller && headerAccessible() &&
                    receivesClick(Int(store.access.number(for: first)!), CGPoint(x: target.midX, y: target.midY)),
                    "A 16-point overrun leaves tab and action clicks above the app, and the app content clickable")
        store.overlays.sync()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.13))
        try require(store.access.currentFrame(first) == target && headerAccessible(),
                    "The post-activation check corrects a late 16-point height change")
        store.receive(readFixtures())
        _ = store.access.setFrame(taller, for: first)
        store.limits.insert(first)
        store.windows = readFixtures()
        store.receive(store.windows)
        try require(matchesPlan() && shell.frame == adjusted && !store.limits.contains(first),
                    "A stale, unchanged oversize frame is repaired without growing the group")
        _ = store.access.setFrame(taller, for: other)
        guard let tabs = shell.header.accessibilityChildren() as? [NSAccessibilityElement], tabs.count >= 2 else {
            throw Failure(description: "Tab controls missing from Accessibility")
        }
        try require(tabs[1].accessibilityPerformPress(), "Selecting the second tab through its button")
        try require(wait(1) { panelCoversOnlyBackground(shell, ids: [other], hidden: [first]) } &&
                    store.overlays.groups[node] === shell && matchesPlan() && shell.frame == adjusted && headerAccessible(),
                    "Switching apps keeps the same physical frame and foreground content")
        try capture("tabs", panel: shell, children: [other].compactMap(store.access.number), pids: pids)
        shell.header.zoom?()
        try require(shell.frame == store.canvas && matchesPlan(), "Maximize a standalone group")
        shell.header.zoom?()
        try require(shell.frame == adjusted && matchesPlan(), "Restore exact pre-zoom geometry")
        shell.header.toggleSplit?()
        try require(panelCoversOnlyBackground(shell, ids: [first, other]) && matchesPlan() &&
                    store.access.currentFrame(first)!.maxX < store.access.currentFrame(other)!.minX,
                    "Both apps remain interactive above one split container")
        try require(wait(1) { gripsReachable([first, other]) }, "The divider belongs to Meld as well")
        shell.shell.slide?(shell.frame.minX + shell.frame.width * 0.4, true)
        let ratio = store.state.group(id: node)?.split
        try require(matchesPlan() && abs((ratio ?? 0) - 0.4) < 0.01, "Split handle changes real pane widths")
        try capture("split", panel: shell, children: [first, other].compactMap(store.access.number), pids: pids)
        shell.shell.resize?(moved.insetBy(dx: 30, dy: 30), true)
        try require(matchesPlan() && ratio == store.state.group(id: node)?.split, "Outer resize preserves the split ratio")
        shell.header.toggleSplit?()
        let beforeResize = store.access.currentFrame(other)!
        let manual = beforeResize.insetBy(dx: 20, dy: 22)
        _ = store.access.setFrame(manual, for: other)
        store.trackNativeResize(id: other, original: beforeResize, actual: manual, finished: false)
        try require(outOfSight(first) && store.access.currentFrame(other) == manual && wait { shell.alphaValue == 0 } &&
                    stage()?.level == .normal,
                    "The window being resized stays, its container is drawn around it")
        store.trackNativeResize(id: other, original: beforeResize, actual: manual, finished: true)
        try require(matchesPlan() && shell.frame == GroupFrame.enclosing(manual), "The container follows native resize")
        let previous = shell.frame
        let center = CGPoint(x: previous.midX, y: previous.midY)
        store.scaleGroup(node, from: previous, by: 0.85, around: center, finished: false)
        try require(outOfSight(first, other), "Pinching uses the same stand-in")
        store.scaleGroup(node, from: previous, by: 0.7, around: center, finished: true)
        try require(matchesPlan() && abs(shell.frame.width - previous.width * 0.7) <= 1,
                    "Continuous scaling uses the initial gesture frame")
        shell.header.move?(CGPoint(x: 40, y: 0), false)
        let lost = shell.frame.offsetBy(dx: 40, dy: 0)
        try require(outOfSight(first, other) && wait(3) { !store.resizing } && matchesPlan() && shell.frame == lost,
                    "A drag without a mouse-up still brings the apps back")
        let original = originals[untouched]!
        let drag = WindowDrag(id: untouched, start: CGPoint(x: original.midX, y: original.maxY - 16), original: original)
        let start = ProcessInfo.processInfo.systemUptime
        store.monitor.merge(drag, with: first, on: main)
        try require(wait(1) {
            guard let target = store.arrangement.plans[main.id]?.targets[untouched] else { return false }
            return store.state.group(id: node)?.active == untouched && store.access.publishedFrame(untouched) == target
        }, "The third window aligns with the group and becomes active")
        print(String(format: "PERF drop to alignment and selection %.2f ms",
                     (ProcessInfo.processInfo.systemUptime - start) * 1000))
        try require(matchesPlan(), "The third window joins the group")
        shell.header.select?(other)
        shell.header.toggleSplit?()
        shell.header.select?(untouched)
        shell.header.select?(first)
        try require(Set(store.arrangement.plans[main.id]!.active) == [first, untouched] && matchesPlan(),
                    "Returning to the left pane preserves the third tab on the right")
        if CGPreflightScreenCaptureAccess() {
            store.controlVisible = true
            store.options.previews = true
            store.previews.update(store)
            for _ in 0..<25 where store.previews.images.isEmpty {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            }
            try require(Set(store.previews.images.keys) == Set([first, untouched]), "Window thumbnails for visible group windows")
            store.controlVisible = false
            store.options.previews = false
            try require(store.previews.images.isEmpty, "Window thumbnails cleared after closing panel")
        } else {
            print("No screen recording permission, skipping thumbnail check")
        }
        shell.header.toggleSplit?()
        shell.header.detach?(untouched)
        try require(store.access.currentFrame(untouched) == originals[untouched] && store.overlays.groups[node] === shell,
                    "A detached third tab restores its own frame only")
        shell.header.detach?(other)
        try require(!shell.isVisible && !bar.isVisible && originals.allSatisfy { store.access.currentFrame($0.key) == $0.value },
                    "Dissolving a group restores each original frame and removes the shell")
        store.attachWindow(first, to: other, activate: true)
        try require(matchesPlan() && store.access.currentFrame(first) == store.access.currentFrame(other),
                    "Drag-merge style attach creates a cross-application group")
        store.select(other, activate: true)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        try require(readFixtures().first?.id == other, "Tab selection changes the actual window order")
        store.dissolveAll()
        try require(originals.allSatisfy { store.access.currentFrame($0.key) == $0.value }, "Restore all three original frames")

        // Simulate an update that restarts the single-window app with a new title.
        let old = windows.first { $0.pid == fixtures[0].processIdentifier }!
        let companion = old.id == first ? other : first
        store.attachWindow(old.id, to: companion, activate: true)
        guard let group = store.state.groupID(for: old.id) else { throw Failure(description: "Missing restart group") }
        store.toggleSplit(group)
        guard let pane = store.arrangement.plans[main.id]?.targets[old.id] else { throw Failure(description: "Missing pane") }
        fixtures[0].terminate()
        try require(wait(2) { !fixtures[0].isRunning }, "The grouped app has quit")
        store.receive(readFixtures())
        try require(store.window(old.id) == nil && store.state.groupID(for: old.id) == group,
                    "Keep the absent app's place in the group")
        let updatedTitle = "更新后的文稿"
        try launch(1, title: updatedTitle)
        try require(wait(3, every: 0.1) {
            store.refresh()
            guard let fresh = store.windows.first(where: { $0.pid == fixtures.last?.processIdentifier }),
                  fresh.id != old.id, fresh.title == updatedTitle else { return false }
            return store.state.group(id: group)?.windows == [companion, fresh.id] &&
                store.state.group(id: group)?.pair == [companion, fresh.id] &&
                store.access.currentFrame(fresh.id) == pane && matchesPlan()
        }, "Relaunched app rejoins the same group in its original split pane")

        // Exercise the production start/stop path with isolated preferences.
        // A fresh store has no AX records, snapshots or cached layout.
        let saved = store.state.group(id: group)
        let targets = store.arrangement.plans[main.id]?.targets
        store.stop()
        let reopened = MeldStore(defaults: defaults)
        reopened.options.excluded = store.options.excluded
        reopened.start()
        defer { reopened.stop() }
        let recovered = wait(3, every: 0.1) {
            guard let expected = targets, expected.count == 2,
                  reopened.desktops[main.id]?.state.group(id: group) == saved,
                  reopened.arrangement.plans[main.id]?.targets == expected,
                  reopened.overlays.groups[group]?.isVisible == true else { return false }
            return expected.allSatisfy { reopened.access.currentFrame($0.key) == $0.value }
        }
        try require(recovered, "Reopening Meld restores the saved group, tabs and both split panes")
    }
}
