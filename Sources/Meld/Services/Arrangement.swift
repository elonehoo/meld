import AppKit
import MeldCore

@MainActor protocol WindowDriver: AnyObject {
    func currentFrame(_ id: String) -> CGRect?
    func setFrame(_ frame: CGRect, for id: String) -> CGRect?
    func raise(_ id: String, activate: Bool)
}

extension WindowAccess: WindowDriver {}

struct Plan: Equatable {
    let layout: LayoutResult
    var targets = [String: CGRect]()
    var groups = [UUID: GroupFrame]()
    var tabs: [UUID: CGRect] { groups.mapValues(\.strip) }
    var active = [String]()

    init(state: ViewState, bounds: CGRect, visible: Set<String>, gap: CGFloat) {
        let hidden = state.hidden(visible: visible)
        layout = state.project(in: bounds.insetBy(dx: gap, dy: gap), hidden: hidden, gap: gap)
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
    private(set) var plans: [String: Plan] = [:]

    init(_ driver: WindowDriver) { self.driver = driver }

    func remember(_ id: String, frame: CGRect) {
        if originals[id] == nil { originals[id] = frame }
    }

    func forget(_ id: String) {
        originals[id] = nil
        owners[id] = nil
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
        for id in Array(originals.keys) { restore(id, displays: displays) }
        plans.removeAll()
    }

    @discardableResult
    func apply(_ state: ViewState, on display: Display, displays: [Display], visible: Set<String>,
               gap: CGFloat, activate: String? = nil, force: Bool = false,
               following: String? = nil, tracking: Bool = false) -> Set<String> {
        let plan = Plan(state: state, bounds: display.usable, visible: visible, gap: gap)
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
        for (id, frame) in plan.targets {
            owners[id] = display.id
            guard id != following, force || old?.targets[id] != frame else { continue }
            if originals[id] == nil {
                guard let before = driver.currentFrame(id) else { issues.insert(id); continue }
                remember(id, frame: before)
            }
            let actual = driver.setFrame(frame, for: id)
            if let actual {
                if abs(frame.width - actual.width) > 6 || abs(frame.height - actual.height) > 6 ||
                    abs(frame.minX - actual.minX) > 6 || abs(frame.minY - actual.minY) > 6 { issues.insert(id) }
            } else { issues.insert(id) }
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
