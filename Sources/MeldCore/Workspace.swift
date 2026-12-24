import Foundation
import CoreGraphics

public enum Preset: String, CaseIterable, Codable {
    case grid, left, right, columns, rows, tabs

    public func make(_ windows: [String]) -> Layout {
        var layout = Layout()
        var used = Set<String>()
        let items = windows.filter { used.insert($0).inserted }
        guard let first = items.first else { return layout }
        layout.dock(first, at: .left)

        // Split once for a whole group, then divide its two parts independently.
        func divide(_ ids: ArraySlice<String>, _ pattern: Preset) {
            guard let anchor = ids.first, ids.count > 1,
                  let target = layout.node(for: anchor) else { return }
            if pattern == .tabs {
                for id in ids.dropFirst() { layout.dock(id, at: .center, beside: target) }
                layout.select(anchor)
                return
            }
            let main = pattern == .left || pattern == .right
            let n = main ? 1 : (ids.count + 1) / 2
            let edge: DockEdge = pattern == .rows ? .bottom : (pattern == .right ? .left : .right)
            layout.dock(ids[ids.startIndex + n], at: edge, beside: target)
            if let parent = layout.parent(of: target) {
                let fraction = main ? 0.57 : Double(n) / Double(ids.count)
                layout.resize(parent, ratio: edge == .right ? fraction : 1 - fraction)
            }
            let child: Preset = main ? .rows : pattern
            divide(ids.prefix(n), child)
            divide(ids.dropFirst(n), child)
        }
        if self == .grid {
            func grid(_ ids: ArraySlice<String>, horizontal: Bool) {
                guard let anchor = ids.first, ids.count > 1, let target = layout.node(for: anchor) else { return }
                let n = (ids.count + 1) / 2
                layout.dock(ids[ids.startIndex + n], at: horizontal ? .right : .bottom, beside: target)
                grid(ids.prefix(n), horizontal: !horizontal)
                grid(ids.dropFirst(n), horizontal: !horizontal)
            }
            grid(items[...], horizontal: true)
        } else {
            divide(items[...], self)
        }
        return layout
    }
}

public struct ViewState: Codable, Equatable {
    public static let desktop = "meld.desktop"
    public var layout: Layout
    public var zoom: UUID?
    public var preset: Preset?
    public var selection: Set<String>?
    /// A group owns its size independently of the window currently shown.
    /// Optional so layouts saved before movable groups can be restored.
    public var groups: [UUID: WindowGroup]?

    public init(layout: Layout = Layout(), zoom: UUID? = nil, preset: Preset? = nil) {
        self.layout = layout
        self.zoom = zoom
        self.preset = preset
    }

    public var ids: [String] { layout.ids.filter { $0 != Self.desktop } }

    public var outsideFrame: Set<String> {
        guard let selection else { return [] }
        return Set(layout.ids).subtracting(selection)
    }

    public func hidden(visible: Set<String>) -> Set<String> {
        let unavailable = Set(ids).subtracting(visible)
        if let selection, selection.isDisjoint(with: visible) { return unavailable }
        return unavailable.union(outsideFrame)
    }

    public mutating func frame(_ ids: Set<String>) {
        let windows = ids.intersection(layout.ids)
        guard !windows.isEmpty else { return }
        zoom = nil
        selection = windows == Set(layout.ids) ? nil : windows
    }

    public mutating func reconnect(_ mapping: [String: String]) {
        layout.remap(mapping)
        if let selection { self.selection = Set(selection.map { mapping[$0] ?? $0 }) }
        if let groups {
            self.groups = groups.mapValues { group in
                var result = group
                result.pair = group.pair?.map { mapping[$0] ?? $0 }
                return result
            }
        }
        normalize()
    }

    public mutating func normalize() {
        if ids.isEmpty { self = ViewState(); return }
        if let selection {
            let kept = selection.intersection(layout.ids)
            self.selection = kept.isEmpty || kept == Set(layout.ids) ? nil : kept
        }
        if var groups {
            for key in Array(groups.keys) {
                let members = layout.windows(in: key)
                guard members.count > 1, !members.contains(Self.desktop), layout.children(of: key).isEmpty else {
                    groups[key] = nil
                    continue
                }
                if let pair = groups[key]?.pair {
                    if pair.count != 2 || !Set(members).isSuperset(of: pair) || pair[0] == pair[1] {
                        groups[key]?.pair = nil
                        groups[key]?.split = nil
                    } else if case .tabs(_, let active) = layout.nodes[key], !pair.contains(active) {
                        // Remember the chosen pair when focus later returns
                        // to the other pane. Match the order of the tab bar.
                        groups[key]?.pair = members.filter { $0 == pair[0] || $0 == active }
                    }
                }
                if groups[key] == WindowGroup() { groups[key] = nil }
            }
            self.groups = groups.isEmpty ? nil : groups
        }
        if let zoom, !layout.contains(zoom) || (zoom == layout.rootID && groups?[zoom]?.frame == nil) {
            self.zoom = nil
        }
    }

    public mutating func dock(_ id: String, edge: DockEdge, target: String? = nil) {
        selection = nil
        if let target, target != id, layout.node(for: target) == nil {
            layout.dock(target, at: .right)
        }
        if layout.rootID == nil && edge != .center {
            layout.dock(Self.desktop, at: .left)
        }
        let node = (target ?? (edge == .center ? ids.first : nil)).flatMap { layout.node(for: $0) }
        // A desktop slot is reserved for floating windows and cannot be a tab.
        if edge == .center && target == Self.desktop {
            layout.remove(id)
        } else {
            layout.dock(id, at: edge, beside: node)
        }
        zoom = nil
        preset = nil
        normalize()
    }

    public mutating func remove(_ id: String) {
        layout.remove(id)
        preset = nil
        normalize()
    }

    /// Build one group without sweeping unrelated windows into it. Reuse an
    /// existing tile when all its tabs are included in this selection.
    public mutating func merge(_ ordered: [String]) {
        var members = Set<String>()
        let ids = ordered.filter { $0 != Self.desktop && members.insert($0).inserted }
        guard ids.count >= 2, let first = ids.first else { return }
        let anchor = ids.first { id in
            guard let node = layout.node(for: id) else { return false }
            return members.isSuperset(of: layout.windows(in: node))
        }
        for id in ids where id != anchor { layout.remove(id) }
        if let anchor, let tile = layout.node(for: anchor) {
            for id in ids where id != anchor { layout.dock(id, at: .center, beside: tile) }
        } else {
            layout.dock(first, at: .right)
            let tile = layout.node(for: first)
            for id in ids.dropFirst() { layout.dock(id, at: .center, beside: tile) }
        }
        layout.select(first)
        zoom = nil
        selection = nil
        preset = layout.rootID == layout.node(for: first) ? .tabs : nil
    }

    public func visibleRoot(hidden: Set<String>) -> UUID? {
        var current = zoom
        while let id = current, hidden.isSuperset(of: layout.windows(in: id)) {
            current = layout.parent(of: id)
        }
        return current ?? layout.rootID
    }

    public func child(towards window: String, hidden: Set<String>) -> UUID? {
        guard let root = visibleRoot(hidden: hidden), var child = layout.node(for: window),
              child != root else { return nil }
        while let parent = layout.parent(of: child) {
            if parent == root { return child }
            child = parent
        }
        return nil
    }
}

public struct SavedView: Codable, Equatable {
    public var state: ViewState
    public var name: String
    public init(state: ViewState, name: String) {
        self.state = state
        self.name = name
    }
}

public struct Workspace: Codable, Equatable {
    public private(set) var state = ViewState()
    public var views: [Int: SavedView] = [:]
    private var past: [ViewState] = []
    private var future: [ViewState] = []
    private enum CodingKeys: CodingKey { case state, views }

    public init() {}
    public var canGoBack: Bool { !past.isEmpty }
    public var canGoForward: Bool { !future.isEmpty }

    public mutating func change(record: Bool = true, _ update: (inout ViewState) -> Void) {
        var next = state
        update(&next)
        next.normalize()
        guard next != state else { return }
        if record {
            past.append(state)
            if past.count > 60 { past.removeFirst() }
            future.removeAll()
        }
        state = next
    }

    public mutating func back() {
        guard let last = past.popLast() else { return }
        future.append(state)
        state = last
    }

    public mutating func forward() {
        guard let next = future.popLast() else { return }
        past.append(state)
        state = next
    }

    public mutating func save(_ slot: Int) {
        guard (1...9).contains(slot), !state.ids.isEmpty else { return }
        views[slot] = SavedView(state: state, name: views[slot]?.name ?? "视图 \(slot)")
    }

    public mutating func reconnect(_ mapping: [String: String]) {
        guard !mapping.isEmpty else { return }
        state.reconnect(mapping)
        for key in views.keys {
            views[key]?.state.reconnect(mapping)
        }
        for i in past.indices { past[i].reconnect(mapping) }
        for i in future.indices { future[i].reconnect(mapping) }
    }
}

public extension LayoutResult {
    func neighbour(of id: UUID, edge: DockEdge) -> LayoutTile? {
        guard let origin = frames[id], edge != .center else { return nil }
        let horizontal = edge == .left || edge == .right
        let sign: CGFloat = edge == .left || edge == .bottom ? -1 : 1
        func distance(_ other: CGRect) -> CGFloat {
            let dx = other.midX - origin.midX
            let dy = other.midY - origin.midY
            let along = (horizontal ? dx : dy) * sign
            let perpendicular = abs(horizontal ? dy : dx)
            let extent = horizontal ? origin.height + other.height : origin.width + other.width
            guard along > 0 else { return .infinity }
            return along + perpendicular * (perpendicular < extent / 2 ? 0.4 : 4)
        }
        return tiles.filter { $0.id != id && distance($0.frame).isFinite }
            .min { distance($0.frame) < distance($1.frame) }
    }
}

public extension DockEdge {
    static func region(at point: CGPoint, in frame: CGRect, fraction: CGFloat = 0.26) -> Self {
        let x = (point.x - frame.minX) / max(1, frame.width)
        let y = (point.y - frame.minY) / max(1, frame.height)
        if min(x, 1-x, y, 1-y) > fraction { return .center }
        if min(x, 1-x) < min(y, 1-y) { return x < 0.5 ? .left : .right }
        return y < 0.5 ? .bottom : .top
    }

    func preview(in rect: CGRect) -> CGRect {
        switch self {
        case .center: return rect
        case .left: return rect.divided(atDistance: rect.width / 2, from: .minXEdge).slice
        case .right: return rect.divided(atDistance: rect.width / 2, from: .maxXEdge).slice
        case .top: return rect.divided(atDistance: rect.height / 2, from: .maxYEdge).slice
        case .bottom: return rect.divided(atDistance: rect.height / 2, from: .minYEdge).slice
        }
    }
}
