import CoreGraphics
import Foundation
import MeldCore

/// In-memory snapshot of a managed window used to detect macOS native window
/// tab switches (NSWindowTabGroup), where switching tabs swaps one CGWindowID /
/// AXUIElement out of kAXWindowsAttribute and brings a sibling tab in.
/// Never persisted to disk.
struct WindowSnapshot: Equatable {
    let id: String
    let pid: pid_t
    let bundleID: String
    let title: String
    let frame: CGRect
    let tabTitles: [String]
    /// Other window IDs of the same PID that were simultaneously on-screen with
    /// this window. Two native tabs in the same NSWindowTabGroup can never be
    /// on-screen at the same time, so peers are guaranteed separate windows.
    var samePIDPeers: Set<String>

    init(window: ManagedWindow, samePIDPeers: Set<String> = []) {
        self.id = window.id
        self.pid = window.pid
        self.bundleID = window.bundleID
        self.title = window.title
        self.frame = window.frame
        self.tabTitles = window.tabTitles
        self.samePIDPeers = samePIDPeers
    }

    init(id: String, pid: pid_t, bundleID: String, title: String, frame: CGRect,
         tabTitles: [String] = [], samePIDPeers: Set<String> = []) {
        self.id = id
        self.pid = pid
        self.bundleID = bundleID
        self.title = title
        self.frame = frame
        self.tabTitles = tabTitles
        self.samePIDPeers = samePIDPeers
    }
}

enum TabReplacement {
    /// Only consider a missing window eligible for native-tab replacement when
    /// at least one companion in the same group is still present on the current
    /// Space. When switching Spaces, every window of another Space's group
    /// disappears together, so other-Space groups are never matched.
    static func eligibleMissing(in state: GroupState, currentIDs: Set<String>) -> [String] {
        var result = [String]()
        for group in state.groups {
            let present = group.windows.filter(currentIDs.contains)
            guard !present.isEmpty, present.count < group.windows.count else { continue }
            result += group.windows.filter { !currentIDs.contains($0) }
        }
        return result
    }

    /// Match vanished managed windows against newly appearing unmanaged windows
    /// from the same process on the same display.
    static func matches(
        missing: [String],
        candidates: [ManagedWindow],
        snapshots: [String: WindowSnapshot],
        targets: [String: CGRect] = [:]
    ) -> [String: String] {
        guard !missing.isEmpty, !candidates.isEmpty else { return [:] }

        struct CandidateMatch {
            let oldID: String
            let newID: String
            let tier: Int // 0 = native AXTabGroup match, 1 = frame match
            let distance: CGFloat
        }

        var scored = [CandidateMatch]()
        for oldID in missing {
            guard let snap = snapshots[oldID] else { continue }
            let reference = targets[oldID] ?? snap.frame
            let oldTabs = Set(snap.tabTitles)
            for candidate in candidates {
                guard candidate.id != oldID,
                      candidate.pid == snap.pid,
                      candidate.bundleID == snap.bundleID,
                      !snap.samePIDPeers.contains(candidate.id) else { continue }

                let newTabs = Set(candidate.tabTitles)
                let tabMatch =
                    (!oldTabs.isEmpty && !candidate.title.isEmpty && oldTabs.contains(candidate.title)) ||
                    (!newTabs.isEmpty && !snap.title.isEmpty && newTabs.contains(snap.title)) ||
                    (!oldTabs.isEmpty && !newTabs.isEmpty && !oldTabs.isDisjoint(with: newTabs))

                let frameMatch = framesMatch(candidate.frame, reference)
                guard tabMatch || frameMatch else { continue }
                scored.append(CandidateMatch(
                    oldID: oldID,
                    newID: candidate.id,
                    tier: tabMatch ? 0 : 1,
                    distance: frameDistance(candidate.frame, reference)
                ))
            }
        }

        scored.sort { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            return a.distance < b.distance
        }

        var mapping = [String: String]()
        var claimed = Set<String>()
        for match in scored {
            guard mapping[match.oldID] == nil, claimed.insert(match.newID).inserted else { continue }
            mapping[match.oldID] = match.newID
        }
        return mapping
    }

    private static func framesMatch(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 16 &&
            abs(a.maxY - b.maxY) <= 16 &&
            abs(a.width - b.width) <= 32 &&
            abs(a.height - b.height) <= 44
    }

    private static func frameDistance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        abs(a.minX - b.minX) + abs(a.maxY - b.maxY) + abs(a.width - b.width) + abs(a.height - b.height)
    }
}
