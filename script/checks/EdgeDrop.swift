import AppKit
import MeldCore

/// MELD_CHECK_EDGE_DROP=1 ./script/check_windows.sh
/// Posts real mouse events. Keep the pointer idle and quit other Meld instances.
/// Uses the existing desktop tiling settings and two disposable fixture apps.
@main @MainActor
enum EdgeDrop {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    // Dispatch AppKit's global mouse monitor and display-link ticks during a drag.
    static func pump(_ seconds: TimeInterval) {
        let end = Date(timeIntervalSinceNow: seconds)
        while Date() < end, let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
    }

    static func wait(_ seconds: TimeInterval = 1, until ready: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            if ready() { return true }
            pump(0.01)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    static func main() {
        do { try run() }
        catch { print("Edge drop check failed: \(error)"); exit(1) }
    }

    static func run() throws {
        try require(ProcessInfo.processInfo.environment["MELD_CHECK_EDGE_DROP"] == "1", "Edge drop requires explicit opt-in")
        try require(WindowAccess.trusted && CGPreflightPostEventAccess(), "Requires Accessibility and event posting access")
        try require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.elonehoo.Meld").isEmpty,
                    "Another instance of Meld could intercept the drag")
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let previousApp = NSWorkspace.shared.frontmostApplication
        defer { previousApp?.activate(options: []) }
        let screens = Display.current()
        guard let primary = screens.first, let screen = screens.max(by: { $0.frame.maxX < $1.frame.maxX }),
              let pointer = CGEvent(source: nil)?.location else { throw Failure(description: "No display or pointer") }
        let area = screen.usable
        try require(area.width >= 1024 && area.height >= 650 && area.maxX == screen.frame.maxX,
                    "Requires a free right edge and at least 1024×650 usable points")
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        var fixtures = [Process]()
        defer { for child in fixtures where child.isRunning { child.terminate() } }
        for index in 1...2 {
            let child = Process()
            child.executableURL = root.appendingPathComponent("Fixture\(index).app/Contents/MacOS/Fixture")
            child.arguments = [String(index)]
            try child.run()
            fixtures.append(child)
        }
        let pids = Set(fixtures.map(\.processIdentifier))
        let suite = "Meld.EdgeDrop.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MeldStore(defaults: defaults)
        store.authorized = true
        store.displays = screens
        store.selected = screen.id
        store.desktops = [:]
        defer { store.stop() }
        func scan() -> [ManagedWindow] {
            store.options.excluded = Set(NSWorkspace.shared.runningApplications
                .filter { !pids.contains($0.processIdentifier) }.compactMap(\.bundleIdentifier))
            return store.access.scan(excluding: store.options.excluded).filter { pids.contains($0.pid) && $0.onScreen }
        }
        try require(wait(3) { store.windows = scan(); return store.windows.count == 3 }, "Fixtures did not open")
        guard let source = store.windows.first(where: { $0.pid == fixtures[0].processIdentifier }),
              let number = store.access.number(for: source.id) else { throw Failure(description: "Missing drag source") }
        let members = store.windows.filter { $0.pid != source.pid }.map(\.id)
        let width = (area.width * 1772 / 3840).rounded()
        let outer = CGRect(x: area.maxX - width - 10, y: area.minY + 10, width: width, height: area.height - 20)
        let pane = GroupFrame.content(in: outer)
        for id in members {
            try require(store.access.setFrame(pane, for: id) == pane, "Cannot place group member on right display")
        }
        try require(wait { members.allSatisfy { store.access.publishedFrame($0) == pane } },
                    "Group members have not reached their initial bounds")
        store.windows = scan()
        try require(store.mergeWindows(members), "Could not prepare right-edge group")
        guard let group = store.state.groupID(for: members[0]), let panel = store.overlays.groups[group],
              panel.frame == outer else { throw Failure(description: "Unexpected initial group bounds") }
        let start = CGPoint(x: pane.minX + 211, y: pane.maxY - 12)
        let end = CGPoint(x: pane.maxX - 1, y: start.y - min(650, floor(pane.height / 2)))
        print("EDGE initial \(pane), group \(outer), drag \(start) to \(end)")
        store.monitor.start()
        defer { CGWarpMouseCursorPosition(pointer) }

        func highlighted() -> Bool {
            NSApp.windows.contains {
                $0.isVisible && $0.ignoresMouseEvents && $0.frame == outer.insetBy(dx: 6, dy: 6)
            }
        }

        // WindowManager draws the right tile with a shadow beyond the screen.
        // Only compare its geometry. No window titles or screenshots are needed.
        let half = screen.frame.divided(atDistance: screen.frame.width / 2, from: .maxXEdge).slice
        let preview = WindowGeometry.flip(half.insetBy(dx: -15, dy: -15), primaryHeight: primary.frame.maxY)
        func systemPreview() throws -> Bool {
            guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                        kCGNullWindowID) as? [[String: Any]] else {
                throw Failure(description: "WindowServer list unavailable")
            }
            return rows.contains { row in
                guard row[kCGWindowOwnerName as String] as? String == "WindowManager",
                      row[kCGWindowLayer as String] as? Int == 0,
                      (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                      let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: bounds) else { return false }
                return abs(rect.minX - preview.minX) < 40 && abs(rect.minY - preview.minY) < 40 &&
                    abs(rect.maxX - preview.maxX) < 40 && abs(rect.maxY - preview.maxY) < 40
            }
        }

        enum Finish { case drop, leave, quit }
        func trial(_ label: String, end: CGPoint, merge: Bool, withOption: Bool,
                   lateOption: Bool = false, finish: Finish = .drop) throws -> Bool {
            // The control exercises native tiling through the very same monitor,
            // with the merge modifier deliberately absent.
            store.options.requireOption = !merge || withOption
            if store.state.groupID(for: source.id) != nil { store.detach(source.id, keepPosition: true) }
            try require(store.access.setFrame(pane, for: source.id) == pane, "Could not reset the drag source")
            store.access.raise(source.id, activate: true)
            try require(wait { store.access.publishedFrame(source.id) == pane &&
                NSWindow.windowNumber(at: start, belowWindowWithWindowNumber: 0) == Int(number) },
                "Source title bar is not exposed")
            store.windows = scan()
            func option(_ down: Bool) {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 58, keyDown: down)!
                event.flags = down ? .maskAlternate : []
                event.post(tap: .cghidEventTap)
            }
            var optionHeld = false
            func post(_ type: CGEventType, _ point: CGPoint) {
                let location = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
                let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: .left)!
                if optionHeld { event.flags = .maskAlternate }
                event.setIntegerValueField(.mouseEventClickState, value: 1)
                event.post(tap: .cghidEventTap)
            }
            try require(NSEvent.pressedMouseButtons == 0 &&
                NSEvent.modifierFlags.intersection([.option, .shift, .control, .command]).isEmpty, "Mouse or modifier in use")
            post(.mouseMoved, start)
            pump(0.08)
            try require(NSWindow.windowNumber(at: start, belowWindowWithWindowNumber: 0) == Int(number) &&
                        store.access.focusedID() == source.id &&
                        hypot(NSEvent.mouseLocation.x - start.x, NSEvent.mouseLocation.y - start.y) < 2,
                        "Aborting before mouse-down outside the fixture")
            if withOption && !lateOption { option(true); optionHeld = true }
            defer { if optionHeld { option(false) } }
            post(.leftMouseDown, start)
            var holding = true
            defer { if holding { post(.leftMouseUp, NSEvent.mouseLocation) } }
            pump(0.08)
            var earlyPreview = false
            for step in 1...48 {
                if withOption && lateOption && step == 24 { option(true); optionHeld = true }
                let progress = CGFloat(step * step) / (48 * 48)
                let point = CGPoint(x: (start.x + (end.x - start.x) * progress).rounded(),
                                    y: (start.y + (end.y - start.y) * progress).rounded())
                post(.leftMouseDragged, point)
                pump(0.01)
                if try systemPreview() { earlyPreview = true }
            }
            let clock = ProcessInfo.processInfo
            let hover = clock.systemUptime
            var highlights = 0, native = 0, overlaps = 0
            repeat {
                pump(0.02)
                let pointer = NSEvent.mouseLocation
                try require(hypot(pointer.x - end.x, pointer.y - end.y) < 2 && NSEvent.pressedMouseButtons & 1 != 0,
                            "Pointer or mouse button changed during hover")
                if clock.systemUptime - hover <= 0.38 {
                    if try systemPreview() { earlyPreview = true }
                    continue
                }
                let meld = highlighted(), system = try systemPreview()
                if meld { highlights += 1 }
                if system { native += 1 }
                if meld && system { overlaps += 1 }
            } while clock.systemUptime - hover < 0.75
            guard let held = store.access.publishedFrame(source.id) else { throw Failure(description: "Lost drag source") }
            print("EDGE \(label) held \(held), early system preview \(earlyPreview), samples Meld \(highlights), native \(native), both \(overlaps)")
            try require(merge ? highlighted() && highlights > 2 : highlights == 0, "Unexpected merge highlight")
            try require(merge ? !earlyPreview && native == 0 : native > 2, "Native right tile preview did not follow merge eligibility")
            try require(pane.contains(NSEvent.mouseLocation) && (end.x < start.x || held.maxX > screen.frame.maxX),
                        "Pointer or dragged window did not reach the expected position")

            // Leaving the group or quitting Meld in mid-drag should immediately
            // restore normal pointer handling and allow the system tile again.
            var dropPoint = end
            if finish != .drop {
                if finish == .quit { store.stop() }
                dropPoint.x = screen.frame.maxX - 2
                post(.leftMouseDragged, dropPoint)
                pump(0.5)
                try require(try systemPreview() && !highlighted(), "Cancelling the merge did not restore native tiling")
            }
            let release = clock.systemUptime
            post(.leftMouseUp, dropPoint)
            holding = false
            var tiled = false, fitSince: TimeInterval?
            var checkedPointer = false
            var last = held
            repeat {
                pump(0.008)
                guard let frame = store.access.publishedFrame(source.id) else { continue }
                let seconds = clock.systemUptime - release
                if optionHeld && seconds > 0.08 { option(false); optionHeld = false }
                if !checkedPointer && seconds > 0.12 {
                    try require(hypot(NSEvent.mouseLocation.x - dropPoint.x, NSEvent.mouseLocation.y - dropPoint.y) < 2,
                                "Pointer did not stay at the physical drop location")
                    checkedPointer = true
                }
                if frame != last {
                    print(String(format: "EDGE %@ +%.1f ms %@", label, seconds * 1000, String(describing: frame)))
                    last = frame
                }
                if abs(frame.maxX - area.maxX) <= 40 && abs(frame.width - area.width / 2) <= 10 &&
                    frame.height >= area.height * 0.9 && frame != pane { tiled = true }
                let selected = store.state.group(id: group)?.active == source.id
                if frame == pane && selected && panel.frame == outer {
                    if fitSince == nil { fitSince = seconds }
                } else { fitSince = nil }
            } while clock.systemUptime - release < (merge && finish == .drop ? 1.35 : 0.8)
            print("EDGE \(label) right tile \(tiled), final \(last), stable merge ms \(fitSince.map { String(Int($0 * 1000)) } ?? "none")")
            try require(checkedPointer && !highlighted() && !store.monitor.tracking &&
                        NSEvent.pressedMouseButtons & 1 == 0 && !NSEvent.modifierFlags.contains(.option),
                        "Release did not clear the drag or restore input state")
            try require(try !systemPreview(), "Native tile preview survived mouse-up")
            if merge && finish == .drop {
                try require(!tiled, "Window briefly entered the native right tile before merging")
                try require((fitSince ?? .infinity) < 0.5 && panel.header.displayedTabOrder.contains(source.id),
                            "Expected a stable merge into the original pane within half a second")
            } else {
                try require(store.state.groupID(for: source.id) == nil, "Control unexpectedly merged")
            }
            return tiled
        }

        let nativeTile = try trial("control", end: end, merge: false, withOption: false)
        _ = try trial("option-edge", end: end, merge: true, withOption: true)
        _ = try trial("option-inside", end: CGPoint(x: pane.minX + floor(width * 0.6), y: end.y),
                      merge: true, withOption: true)
        _ = try trial("option-late", end: CGPoint(x: start.x - 21, y: start.y - 73),
                      merge: true, withOption: true, lateOption: true)
        _ = try trial("plain-edge", end: end, merge: true, withOption: false)
        try require(try trial("leave", end: end, merge: true, withOption: true, finish: .leave),
                    "Leaving the highlight must allow native tiling")
        try require(try trial("quit", end: end, merge: true, withOption: true, finish: .quit),
                    "Quitting Meld must allow native tiling")
        try require(nativeTile, "Control did not trigger macOS tiling. Tiling conflict remains unverified")
        print("✓ Native right tiling without a merge and stable placement with a merge")
    }
}
