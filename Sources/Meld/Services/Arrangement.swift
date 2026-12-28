import AppKit
import MeldCore

@MainActor protocol WindowDriver: AnyObject {
    func currentFrame(_ id: String) -> CGRect?
    func setFrame(_ frame: CGRect, for id: String) -> CGRect?
    /// Moves several windows at the same time without waiting for them.
    func send(_ frames: [String: CGRect], from current: [String: CGRect])
    func waitForArrivals()
    func raise(_ id: String, activate: Bool)
}

extension WindowAccess: WindowDriver {}

struct Plan: Equatable {
    let projected: [ProjectedGroup]
    var targets = [String: CGRect]()
    var groups = [UUID: GroupFrame]()
    var tabs: [UUID: CGRect] { groups.mapValues(\.strip) }
    var active = [String]()

    init(state: GroupState, bounds: CGRect, visible: Set<String>, inset: CGFloat = 10,
         bottomLimits: [String: CGFloat] = [:]) {
        let base = state.project(in: bounds.insetBy(dx: inset, dy: inset), visible: visible)
        let adjusted = base.map { item -> ProjectedGroup in
            guard !bottomLimits.isEmpty,
                  let floor = item.windows.compactMap({ bottomLimits[$0] }).max() else { return item }
            let delta = floor - item.frame.minY
            guard delta > 0, item.frame.height - delta >= 170 else { return item }
            let outer = item.frame.divided(atDistance: delta, from: .minYEdge).remainder
            return ProjectedGroup(
                id: item.id, frame: outer, windows: item.windows,
                active: item.active, pair: item.pair, split: item.split, zoomed: item.zoomed
            )
        }
        projected = adjusted
        for item in adjusted {
            if item.frame.height > 80 && item.frame.width > 54 {
                let group = GroupFrame(group: item)
                groups[item.id] = group
                for (id, rect) in group.panes { targets[id] = rect.integral }
                active += (group.pair ?? []).filter { $0 != item.active }
            } else {
                for id in item.windows { targets[id] = item.frame.integral }
            }
            active.append(item.active)
        }
    }
}

/// Original frames survive container moves, pane changes and tab switches.
@MainActor
final class Arrangement {
    private let driver: WindowDriver
    private var originals: [String: CGRect] = [:]
    private var owners: [String: String] = [:]
    private var failed = Set<String>()
    /// A timeout needs another attempt. A known size constraint does not.
    private(set) var pending = Set<String>()
    private var unresolved: [String: CGRect] = [:]
    private var bottomLimits: [String: (display: Display, y: CGFloat)] = [:]
    /// Windows waiting out of sight while the stage shows a picture of them,
    /// with the frame each one left. An entry stays until the window has been
    /// seen in its new place, so an app that hangs can't lose its window.
    private(set) var away: [String: CGRect] = [:]
    private(set) var plans: [String: Plan] = [:]

    init(_ driver: WindowDriver) { self.driver = driver }

    func remember(_ id: String, frame: CGRect) {
        if originals[id] == nil { originals[id] = frame }
    }

    func transfer(_ id: String, to display: String) {
        owners[id] = display
        bottomLimits[id] = nil
    }

    func forget(_ id: String) {
        originals[id] = nil
        owners[id] = nil
        failed.remove(id)
        pending.remove(id)
        unresolved[id] = nil
        bottomLimits[id] = nil
        away[id] = nil
    }

    /// Transfer bookkeeping when an app relaunches or a native tab takes the
    /// place of another. Deliberately leaves `plans` untouched
    /// so the next `apply` enforces the group frame on the newly visible tab.
    func replace(_ mapping: [String: String]) {
        guard !mapping.isEmpty else { return }
        var nextOriginals = originals
        var nextOwners = owners
        var nextAway = away
        var nextBottom = bottomLimits
        for (old, new) in mapping where old != new {
            if let orig = originals[old] {
                if nextOriginals[new] == nil { nextOriginals[new] = orig }
                if !mapping.values.contains(old) { nextOriginals[old] = nil }
            }
            if let owner = owners[old] {
                nextOwners[new] = owner
                if !mapping.values.contains(old) { nextOwners[old] = nil }
            }
            if let parked = away[old] {
                nextAway[new] = parked
                if !mapping.values.contains(old) { nextAway[old] = nil }
            }
            if let limit = bottomLimits[old] {
                nextBottom[new] = limit
                if !mapping.values.contains(old) { nextBottom[old] = nil }
            }
            failed.remove(old)
            pending.remove(old)
            unresolved[old] = nil
        }
        originals = nextOriginals
        owners = nextOwners
        away = nextAway
        bottomLimits = nextBottom
    }

    func restore(_ id: String, displays: [Display], keep: Bool = false) {
        defer { if !keep { forget(id) } }
        guard var frame = originals[id], let screen = displays.owner(of: frame) else { return }
        let bounds = screen.usable
        if !displays.contains(where: { $0.frame.contains(CGPoint(x: frame.midX, y: frame.maxY - 12)) }) {
            frame.size.width = min(bounds.width, frame.width)
            frame.size.height = min(bounds.height, frame.height)
            frame.origin = CGPoint(x: bounds.midX - frame.width/2, y: bounds.midY - frame.height/2)
        }
        if driver.setFrame(frame, for: id) != nil { away[id] = nil }
    }

    func restoreAll(displays: [Display]) {
        // Meld may be quitting. Leave the request with an app that is busy.
        bringBack(originals)
        for id in Array(originals.keys) { restore(id, displays: displays) }
        plans.removeAll()
    }

    func sendAway(_ frames: [String: CGRect], from display: Display, displays: [Display]) {
        let leaving = frames.filter { originals[$0.key] != nil && away[$0.key] == nil }
        away.merge(leaving) { old, _ in old }
        driver.send(leaving.mapValues { displays.parking(for: $0, from: display) }, from: leaving)
    }

    /// Everyone returns at once, so a slow app doesn't hold up the others.
    private func bringBack(_ targets: [String: CGRect]) {
        guard !away.isEmpty else { return }
        driver.send(away.merging(targets) { _, new in new }.filter { away[$0.key] != nil }, from: [:])
        driver.waitForArrivals()
    }

    /// Some windows are pushed up to leave space at the bottom of a display.
    /// Check that a shorter frame actually fits before applying the same lower
    /// bound to its companions. Never save this device constraint in a layout.
    func fitAboveBottom(_ group: GroupFrame, on display: Display, hidden: Set<String> = []) -> Bool {
        for (id, pane) in group.panes where !hidden.contains(id) {
            guard originals[id] != nil, let actual = driver.currentFrame(id),
                  group.overlapsHeader(actual), actual.size == pane.size,
                  actual.minX == pane.minX, actual.minY > pane.minY,
                  actual.minY - display.usable.minY < GroupFrame.header * 2,
                  bottomLimits[id]?.display != display || bottomLimits[id]?.y != actual.minY else { continue }
            var shorter = pane
            shorter.size.height = pane.maxY - actual.minY
            shorter.origin.y = actual.minY
            guard shorter.height >= 126 else { continue }
            if driver.setFrame(shorter, for: id) == shorter {
                bottomLimits[id] = (display, actual.minY)
                return true
            }
            _ = driver.setFrame(pane, for: id)
        }
        return false
    }

    /// A browser may grow back into the tab strip *after* AXRaise succeeds.
    /// Recheck only visible panes and never fight a stable size constraint.
    @discardableResult
    func protectHeader(_ node: UUID, on display: String) -> Bool {
        guard let plan = plans[display], let group = plan.groups[node] else { return false }
        var blocked = false
        for id in plan.active {
            guard let target = group.panes[id], let current = driver.currentFrame(id) else { continue }
            guard group.overlapsHeader(current) else {
                unresolved[id] = nil
                if current == target { failed.remove(id) }
                continue
            }
            guard unresolved[id] != current, originals[id] != nil else { blocked = true; continue }
            let after = driver.setFrame(target.integral, for: id) ?? current
            if group.overlapsHeader(after) {
                failed.insert(id)
                unresolved[id] = after
                blocked = true
            } else {
                unresolved[id] = nil
                if after == target { failed.remove(id) }
            }
        }
        return blocked
    }

    func plan(_ state: GroupState, on display: Display, visible: Set<String>, inset: CGFloat) -> Plan {
        Plan(state: state, bounds: display.usable, visible: visible, inset: inset,
             bottomLimits: bottomLimits.compactMapValues { $0.display == display ? $0.y : nil })
    }

    /// Only the stage moves during a drag. The apps are given one final frame.
    func preview(_ state: GroupState, on display: Display, visible: Set<String>, inset: CGFloat = 10) {
        plans[display.id] = plan(state, on: display, visible: visible, inset: inset)
    }

    @discardableResult
    func apply(_ state: GroupState, on display: Display, displays: [Display], visible: Set<String>,
               inset: CGFloat = 10, activate: String? = nil, force: Bool = false,
               frontDropFrame: CGRect? = nil, hidden: Set<String> = []) -> Set<String> {
        let plan = plan(state, on: display, visible: visible, inset: inset)
        let returning = away
        bringBack(plan.targets)
        for id in returning.keys where plan.targets[id] == nil && driver.currentFrame(id) != nil { away[id] = nil }
        let old = plans[display.id]
        let members = Set(state.ids)
        for id in owners.keys.filter({ owners[$0] == display.id && !members.contains($0) }) {
            restore(id, displays: displays)
        }
        var issues = Set<String>()
        let retrying = pending
        // The front window has already reached the requested pane. Asking
        // the app to resize and activate again can block while it redraws.
        let arrived = activate.flatMap { id in
            frontDropFrame != nil && plan.targets[id] == frontDropFrame && originals[id] != nil ? id : nil
        }
        let newlyActive = Set(plan.active).subtracting(old?.active ?? [])
        for (id, frame) in plan.targets {
            owners[id] = display.id
            if id == arrived || hidden.contains(id) {
                pending.remove(id)
                failed.remove(id)
                unresolved[id] = nil
                away[id] = nil
                continue
            }
            if !force, old?.targets[id] == frame, !failed.contains(id), !retrying.contains(id), returning[id] == nil {
                guard newlyActive.contains(id) || activate == id, driver.currentFrame(id) != frame else { continue }
            }
            unresolved[id] = nil
            if originals[id] == nil {
                guard let before = driver.currentFrame(id) else { issues.insert(id); pending.insert(id); continue }
                remember(id, frame: before)
            }
            let actual = driver.setFrame(frame, for: id)
            if let actual {
                pending.remove(id)
                away[id] = nil
                if abs(frame.width - actual.width) > 6 || abs(frame.height - actual.height) > 6 ||
                    abs(frame.minX - actual.minX) > 6 || abs(frame.minY - actual.minY) > 6 ||
                    actual.maxY > frame.maxY + 1 { issues.insert(id) }
            } else { issues.insert(id); pending.insert(id) }
            if issues.contains(id) { failed.insert(id) } else { failed.remove(id) }
        }
        for group in plan.projected {
            guard force || old?.projected.first(where: { $0.id == group.id }) != group ||
                    group.windows.contains(where: retrying.contains) else { continue }
            for id in group.pair ?? [group.active] where id != group.active && !pending.contains(id) {
                driver.raise(id, activate: false)
            }
            if group.active != activate, !pending.contains(group.active) { driver.raise(group.active, activate: false) }
        }
        if let activate, activate != arrived, plan.active.contains(activate), !pending.contains(activate) {
            driver.raise(activate, activate: true)
        }
        plans[display.id] = plan
        return issues
    }
}
