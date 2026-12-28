import ApplicationServices
import Foundation

/// Watches focus and window-change notifications on the specific apps that
/// currently participate in Meld groups, so switching a macOS native window
/// tab (such as in VS Code, Finder, Safari, or Terminal) is detected immediately
/// instead of waiting for the periodic scan.
@MainActor
final class AppWindowObserver {
    struct Entry: @unchecked Sendable {
        let observer: AXObserver
        let app: AXUIElement
        let notifications: [String]

        func detach() {
            // Stop callbacks to the unretained target before releasing it.
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            DispatchQueue.global(qos: .utility).async {
                for name in notifications {
                    AXObserverRemoveNotification(observer, app, name as CFString)
                }
            }
        }
    }

    private var entries: [pid_t: Entry] = [:]
    private var requested = Set<pid_t>()
    private var pending = Set<pid_t>()
    private let onChange: @MainActor () -> Void
    private let register: @Sendable (pid_t, AppWindowObserver) -> Entry?

    init(register: @escaping @Sendable (pid_t, AppWindowObserver) -> Entry? = { subscribe($0, target: $1) },
         onChange: @escaping @MainActor () -> Void) {
        self.register = register
        self.onChange = onChange
    }

    deinit {
        for entry in entries.values { entry.detach() }
    }

    func watch(pids: Set<pid_t>) {
        requested = pids.filter { $0 > 0 }
        for pid in Set(entries.keys).subtracting(requested) {
            entries.removeValue(forKey: pid)?.detach()
        }
        for pid in requested where entries[pid] == nil && pending.insert(pid).inserted {
            // Registering with a busy app can block. Hold the callback target
            // until registration finishes, but attach only if still requested.
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let entry = register(pid, self)
                DispatchQueue.main.async { [self] in
                    pending.remove(pid)
                    guard let entry else { return }
                    guard requested.contains(pid) else { entry.detach(); return }
                    entries[pid] = entry
                    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(entry.observer), .commonModes)
                }
            }
        }
    }

    func stop() {
        watch(pids: [])
    }

    nonisolated private static func subscribe(_ pid: pid_t, target: AppWindowObserver) -> Entry? {
        var observer: AXObserver?
        let status = AXObserverCreate(pid, { _, _, _, refcon in
            guard let refcon else { return }
            let target = Unmanaged<AppWindowObserver>.fromOpaque(refcon).takeUnretainedValue()
            DispatchQueue.main.async { target.onChange() }
        }, &observer)
        guard status == .success, let observer else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        let refcon = Unmanaged.passUnretained(target).toOpaque()
        var registered = [String]()
        for name in [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowCreatedNotification,
                     kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification] {
            let err = AXObserverAddNotification(observer, app, name as CFString, refcon)
            if err == .cannotComplete { break }
            if err == .success || err == .notificationAlreadyRegistered {
                registered.append(name)
            }
        }
        guard !registered.isEmpty else { return nil }
        return Entry(observer: observer, app: app, notifications: registered)
    }
}
