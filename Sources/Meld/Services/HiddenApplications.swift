import AppKit

@MainActor protocol TabApplication: AnyObject {
    var isTerminated: Bool { get }
    var isHidden: Bool { get }
    func hide() -> Bool
    func unhide() -> Bool
}

extension NSRunningApplication: TabApplication {}

/// Hiding an app is safe only when all its windows belong to the background
/// of this group. Some apps expose each native tab as a separate AX window.
enum BackgroundWindows {
    static func coversApplication(requested: Int, total: Int, nativeTabs: [String], titles: [String]) -> Bool {
        guard requested > 0, total >= requested else { return false }
        if requested == total { return true }
        guard requested == 1, nativeTabs.count == total, titles.count == total,
              !titles.contains(""), Set(titles).count == total else { return false }
        return Set(nativeTabs) == Set(titles)
    }
}

/// Only retain apps hidden by this instance of Meld. Holding the actual
/// application object avoids sending an unhide to a reused process ID.
@MainActor
final class HiddenApplications {
    private struct Entry {
        let app: any TabApplication
        let tabs: Set<String>
        let requested: TimeInterval
        var confirmed = false
    }
    private struct Restore {
        let app: any TabApplication
        var tabs: Set<String>
        let requested: TimeInterval
        var lastAttempt: TimeInterval
        var retries = 0
        var awaitingHideUntil: TimeInterval
    }
    private static let retryIntervals: [TimeInterval] = [0.2, 0.6, 1.5]
    private var entries = [ObjectIdentifier: Entry]()
    private var restoring = [ObjectIdentifier: Restore]()
    var ids: Set<String> { Set(entries.values.flatMap(\.tabs)) }
    var pendingIDs: Set<String> { Set(restoring.values.flatMap(\.tabs)) }
    var hasPendingRestores: Bool { !restoring.isEmpty }
    func isRestoring(_ id: String) -> Bool { restoring.values.contains { $0.tabs.contains(id) } }
    func needsFollowUp(now: TimeInterval) -> Bool {
        restoring.values.contains { now - $0.requested < 0.5 }
    }

    // A restore may briefly be the only member left after closing a pane.
    // A prolonged wait, however, must not pin the group to every Space.
    func waitingForPeer(now: TimeInterval) -> Set<String> {
        Set(restoring.values.filter { now - $0.requested >= 2 }.flatMap(\.tabs))
    }

    /// Accessibility can temporarily stop listing the window during either
    /// half of the transition. Keep the last verified handle, but let an
    /// actually closed window or a replacement through after the transition.
    func retainMissing(_ id: String, now: TimeInterval) -> Bool {
        if let entry = entries.values.first(where: { $0.tabs.contains(id) }) {
            return !entry.app.isTerminated && (entry.app.isHidden || now - entry.requested < 2)
        }
        guard let request = restoring.values.first(where: { $0.tabs.contains(id) }) else { return false }
        return !request.app.isTerminated && (request.app.isHidden || now - request.lastAttempt < 2)
    }

    @discardableResult
    func hide(_ app: any TabApplication, tabs: Set<String>, now: TimeInterval) -> Bool {
        let key = ObjectIdentifier(app)
        guard !tabs.isEmpty, entries[key] == nil, restoring[key] == nil, tabs.isDisjoint(with: ids),
              !tabs.contains(where: isRestoring), !app.isTerminated, !app.isHidden else { return false }
        // AppKit's immediate return value can precede the visibility change.
        // Track the request until a fresh scan can confirm what happened.
        _ = app.hide()
        entries[key] = Entry(app: app, tabs: tabs, requested: now)
        return true
    }

    func restore(_ tabs: Set<String>, now: TimeInterval, retryPending: Bool = false) {
        // Explicit re-selection, detaching, disabling the option and quitting
        // can all happen while the previous request is still in flight.
        for (key, request) in restoring where retryPending && !request.tabs.isDisjoint(with: tabs) {
            guard !request.app.isTerminated else { restoring[key] = nil; continue }
            if request.app.isHidden {
                _ = request.app.unhide()
                restoring[key]?.lastAttempt = now
            }
        }
        for (key, entry) in entries where !entry.tabs.isDisjoint(with: tabs) {
            entries[key] = nil
            guard !entry.app.isTerminated else { continue }
            let deadline = entry.confirmed || entry.app.isHidden ? now : entry.requested + 2
            restoring[key] = Restore(app: entry.app, tabs: entry.tabs, requested: now,
                                     lastAttempt: now, awaitingHideUntil: deadline)
            _ = entry.app.unhide()
        }
    }

    /// A delayed unhide from an earlier selection must not win a rapid
    /// sequence of tab switches. A user-initiated unhide should select it.
    func reconcile(onScreen: Set<String>, now: TimeInterval, present: Set<String>? = nil,
                   minimized: Set<String> = []) -> (arrived: Set<String>, external: Set<String>) {
        var arrived = Set<String>()
        for (key, var request) in restoring {
            guard !request.app.isTerminated else { restoring[key] = nil; continue }
            if request.app.isHidden {
                // The hide can complete after the user already selected this
                // app again. Retry only the app we hid, at bounded intervals.
                request.awaitingHideUntil = now
                if request.retries < Self.retryIntervals.count,
                   now - request.lastAttempt >= Self.retryIntervals[request.retries] {
                    _ = request.app.unhide()
                    request.retries += 1
                    request.lastAttempt = now
                }
            } else {
                request.tabs.subtract(minimized)
                if let present { request.tabs.formIntersection(present) }
                // A pre-hide snapshot is not evidence of a completed round trip.
                if now >= request.awaitingHideUntil {
                    arrived.formUnion(request.tabs.intersection(onScreen))
                    request.tabs.subtract(onScreen)
                }
            }
            restoring[key] = request.tabs.isEmpty ? nil : request
        }
        var external = Set<String>()
        for (key, entry) in entries {
            if entry.app.isTerminated {
                entries[key] = nil
            } else if entry.app.isHidden {
                entries[key]?.confirmed = true
            } else if entry.confirmed && !entry.tabs.isDisjoint(with: onScreen) {
                entries[key] = nil
                external.formUnion(entry.tabs.intersection(onScreen))
            } else if !entry.confirmed && now - entry.requested > 2 && !entry.tabs.isDisjoint(with: onScreen) {
                // The application declined the request. Leave it stacked.
                entries[key] = nil
            }
        }
        return (arrived, external)
    }
}
