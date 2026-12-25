import ApplicationServices
import Foundation

/// Watches focus and window-change notifications on the specific apps that
/// currently participate in Meld groups, so switching a macOS native window
/// tab (such as in VS Code, Finder, Safari, or Terminal) is detected immediately
/// instead of waiting for the periodic scan.
@MainActor
final class AppWindowObserver {
    private struct Entry {
        let observer: AXObserver
        let app: AXUIElement
    }

    nonisolated private static let notifications: [String] = [
        kAXFocusedWindowChangedNotification,
        kAXMainWindowChangedNotification,
        kAXWindowCreatedNotification,
    ]

    private var entries: [pid_t: Entry] = [:]
    private let onChange: @MainActor () -> Void

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    deinit {
        for entry in entries.values {
            for name in Self.notifications {
                AXObserverRemoveNotification(entry.observer, entry.app, name as CFString)
            }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(entry.observer), .commonModes)
        }
    }

    func watch(pids: Set<pid_t>) {
        let valid = Set(pids.filter { $0 > 0 })
        for pid in Set(entries.keys).subtracting(valid) {
            remove(pid)
        }
        for pid in valid where entries[pid] == nil {
            add(pid)
        }
    }

    func stop() {
        for pid in Array(entries.keys) { remove(pid) }
    }

    private func add(_ pid: pid_t) {
        var observer: AXObserver?
        let status = AXObserverCreate(pid, { _, _, _, refcon in
            guard let refcon else { return }
            let target = Unmanaged<AppWindowObserver>.fromOpaque(refcon).takeUnretainedValue()
            DispatchQueue.main.async { target.onChange() }
        }, &observer)
        guard status == .success, let observer else { return }
        let app = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var registered = false
        for name in Self.notifications {
            let err = AXObserverAddNotification(observer, app, name as CFString, refcon)
            if err == .success || err == .notificationAlreadyRegistered {
                registered = true
            }
        }
        guard registered else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        entries[pid] = Entry(observer: observer, app: app)
    }

    private func remove(_ pid: pid_t) {
        guard let entry = entries.removeValue(forKey: pid) else { return }
        for name in Self.notifications {
            AXObserverRemoveNotification(entry.observer, entry.app, name as CFString)
        }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(entry.observer), .commonModes)
    }
}
