import AppKit
import MeldCore

@MainActor protocol WindowDriver: AnyObject {
    func currentFrame(_ id: String) -> CGRect?
    func setFrame(_ frame: CGRect, for id: String) -> CGRect?
    func setLiveFrame(_ frame: CGRect, from previous: CGRect, for id: String)
    func finishLiveFrames()
    func raise(_ id: String, activate: Bool)
}

extension WindowAccess: WindowDriver {}

struct Plan: Equatable {
    let layout: LayoutResult
    var targets = [String: CGRect]()
    var groups = [UUID: GroupFrame]()
    var tabs: [UUID: CGRect] { groups.mapValues(\.strip) }
    var active = [String]()

    init(state: ViewState, bounds: CGRect, visible: Set<String>, gap: CGFloat,
         bottomLimits: [String: CGFloat] = [:]) {
        let hidden = state.hidden(visible: visible)
        let projected = state.project(in: bounds.insetBy(dx: gap, dy: gap), hidden: hidden, gap: gap)
        var frames = projected.frames
        let adjusted = projected.tiles.map { tile -> LayoutTile in
            guard !bottomLimits.isEmpty, state.layout.windows(in: tile.id).count > 1,
                  let floor = tile.windows.compactMap({ bottomLimits[$0] }).max() else { return tile }
            let inset = floor - GroupFrame.rim - tile.frame.minY
            guard inset > 0, tile.frame.height - inset >= 170 else { return tile }
            let outer = tile.frame.divided(atDistance: inset, from: .minYEdge).remainder
            frames[tile.id] = outer
            return LayoutTile(id: tile.id, frame: outer, windows: tile.windows, active: tile.active)
        }
        layout = LayoutResult(tiles: adjusted, seams: projected.seams, frames: frames)
        for tile in layout.tiles where tile.active != ViewState.desktop {
            if state.layout.windows(in: tile.id).count > 1 && tile.frame.height > 80 && tile.frame.width > 54 {
                let group = GroupFrame(tile: tile, group: state.groups?[tile.id])
                groups[tile.id] = group
                for (id, rect) in group.panes { targets[id] = rect.integral }
                active += (group.pair ?? []).filter { $0 != tile.active }
            } else {
                for id in tile.windows { targets[id] = tile.frame.integral }
            }
            active.append(tile.active)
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
    private var unresolved: [String: CGRect] = [:]
    private var bottomLimits: [String: (display: Display, y: CGFloat)] = [:]
    private var liveWindows = Set<String>()
    private(set) var plans: [String: Plan] = [:]

    init(_ driver: WindowDriver) { self.driver = driver }

    func remember(_ id: String, frame: CGRect) {
        if originals[id] == nil { originals[id] = frame }
    }

    func forget(_ id: String) {
        originals[id] = nil
        owners[id] = nil
        failed.remove(id)
        unresolved[id] = nil
        bottomLimits[id] = nil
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
        _ = driver.setFrame(frame, for: id)
    }

    func restoreAll(displays: [Display]) {
        driver.finishLiveFrames()
        liveWindows.removeAll()
        for id in Array(originals.keys) { restore(id, displays: displays) }
        plans.removeAll()
    }

    /// Some windows are pushed up to leave space at the bottom of a display.
    /// Check that a shorter frame actually fits before applying the same lower
    /// bound to its companions. Never save this device constraint in a layout.
    func fitAboveBottom(_ group: GroupFrame, on display: Display) -> Bool {
        for (id, pane) in group.panes {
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

    @discardableResult
    func apply(_ state: ViewState, on display: Display, displays: [Display], visible: Set<String>,
               gap: CGFloat, activate: String? = nil, force: Bool = false,
               following: String? = nil, tracking: Bool = false) -> Set<String> {
        let settling = tracking ? Set<String>() : liveWindows
        if !settling.isEmpty {
            driver.finishLiveFrames()
            liveWindows.removeAll(keepingCapacity: true)
        }
        let plan = Plan(state: state, bounds: display.usable, visible: visible, gap: gap,
                        bottomLimits: bottomLimits.compactMapValues { $0.display == display ? $0.y : nil })
        let old = plans[display.id]
        let members = Set(state.ids)
        for id in owners.keys.filter({ owners[$0] == display.id && !members.contains($0) }) {
            restore(id, displays: displays)
        }
        // Focusing the reserved desktop makes every managed window float temporarily.
        if plan.active.isEmpty && plan.layout.tiles.first?.active == ViewState.desktop {
            for id in members.intersection(visible) { restore(id, displays: displays, keep: true) }
        }
        var issues = Set<String>()
        let newlyActive = Set(plan.active).subtracting(old?.active ?? [])
        for (id, frame) in plan.targets {
            owners[id] = display.id
            guard id != following else { continue }
            if !force, old?.targets[id] == frame, !failed.contains(id), !settling.contains(id) {
                guard newlyActive.contains(id) || activate == id, driver.currentFrame(id) != frame else { continue }
            }
            unresolved[id] = nil
            if tracking, let previous = old?.targets[id], originals[id] != nil {
                guard previous != frame else { continue }
                liveWindows.insert(id)
                driver.setLiveFrame(frame, from: previous, for: id)
                continue
            }
            if originals[id] == nil {
                guard let before = driver.currentFrame(id) else { issues.insert(id); failed.insert(id); continue }
                remember(id, frame: before)
            }
            let actual = driver.setFrame(frame, for: id)
            if let actual {
                if abs(frame.width - actual.width) > 6 || abs(frame.height - actual.height) > 6 ||
                    abs(frame.minX - actual.minX) > 6 || abs(frame.minY - actual.minY) > 6 ||
                    actual.maxY > frame.maxY + 1 { issues.insert(id) }
            } else { issues.insert(id) }
            if issues.contains(id) { failed.insert(id) } else { failed.remove(id) }
        }
        // Re-raise all selected tabs after changing the zoom level or tab set.
        if !tracking && (force || old?.active != plan.active || old?.targets != plan.targets) {
            for id in plan.active where id != activate { driver.raise(id, activate: false) }
        }
        if let activate, plan.active.contains(activate) { driver.raise(activate, activate: true) }
        plans[display.id] = plan
        return issues
    }
}
