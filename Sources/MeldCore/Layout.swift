import Foundation

public enum DockEdge: String, Codable, CaseIterable {
    case left, right, top, bottom, center
}

/// A display's split tree. IDs belong to locations in the tree, not window titles.
/// A flat table keeps saved layouts shallow even for deeply nested splits.
public struct Layout: Codable, Equatable {
    enum Node: Codable, Equatable {
        case tabs([String], active: String)
        case split(vertical: Bool, ratio: Double, first: UUID, second: UUID)
    }

    public private(set) var rootID: UUID?
    private(set) var nodes: [UUID: Node] = [:]

    public init() {}

    public var ids: [String] { rootID.map(windows(in:)) ?? [] }

    public func contains(_ node: UUID) -> Bool { nodes[node] != nil }

    public func node(for window: String) -> UUID? {
        nodes.first {
            guard case .tabs(let tabs, _) = $0.value else { return false }
            return tabs.contains(window)
        }?.key
    }

    public func parent(of node: UUID) -> UUID? {
        nodes.first {
            guard case .split(_, _, let a, let b) = $0.value else { return false }
            return a == node || b == node
        }?.key
    }

    /// Left before right, bottom before top (AppKit coordinates).
    public func children(of node: UUID) -> [UUID] {
        guard case .split(_, _, let a, let b) = nodes[node] else { return [] }
        return [a, b]
    }

    public func windows(in node: UUID) -> [String] {
        var result: [String] = []
        var stack = [node]
        while let id = stack.popLast() {
            switch nodes[id] {
            case .tabs(let tabs, _):
                result += tabs
            case .split(_, _, let a, let b):
                stack.append(b)
                stack.append(a)
            case nil:
                break
            }
        }
        return result
    }

    /// Moving a single-window tile keeps its ID, so a saved view can follow it.
    /// A center drop on a whole branch targets its first tile.
    public mutating func dock(_ window: String, at edge: DockEdge, beside target: UUID? = nil) {
        guard var destination = target.flatMap({ contains($0) ? $0 : nil }) ?? rootID else {
            let id = UUID()
            nodes[id] = .tabs([window], active: window)
            rootID = id
            return
        }
        if edge == .center {
            while case .split(_, _, let first, _) = nodes[destination] {
                destination = first
            }
        }

        let vertical = edge == .left || edge == .right
        let leading = edge == .left || edge == .bottom
        var tileID = UUID()
        if let source = node(for: window), case .tabs(let tabs, _) = nodes[source] {
            if source == destination && (edge == .center || tabs.count == 1) {
                select(window)
                return
            }
            if tabs.count == 1 {
                tileID = source
                // Keep a resized split and its saved ID when reordering siblings.
                if edge != .center, let pair = parent(of: source),
                   case .split(let axis, let ratio, let a, let b) = nodes[pair] {
                    let sibling = a == source ? b : a
                    if destination == pair || destination == sibling {
                        nodes[pair] = .split(vertical: vertical, ratio: vertical == axis ? ratio : 0.5,
                                            first: leading ? source : sibling,
                                            second: leading ? sibling : source)
                        return
                    }
                }
            }
            remove(window)
        }

        if case .tabs(let tabs, _) = nodes[destination], edge == .center {
            nodes[destination] = .tabs(tabs + [window], active: window)
            return
        }
        let splitID = UUID()
        replaceChild(destination, with: splitID)
        nodes[tileID] = .tabs([window], active: window)
        nodes[splitID] = .split(
            vertical: vertical, ratio: 0.5,
            first: leading ? tileID : destination, second: leading ? destination : tileID
        )
    }

    public mutating func remove(_ window: String) {
        guard let tile = node(for: window),
              case .tabs(var tabs, let active) = nodes[tile],
              let index = tabs.firstIndex(of: window) else { return }
        tabs.remove(at: index)
        if !tabs.isEmpty {
            let next = active == window ? tabs[min(index, tabs.count - 1)] : active
            nodes[tile] = .tabs(tabs, active: next)
            return
        }
        nodes.removeValue(forKey: tile)
        if let split = parent(of: tile),
           let sibling = children(of: split).first(where: { $0 != tile }) {
            replaceChild(split, with: sibling)
            nodes.removeValue(forKey: split)
        } else {
            rootID = nil
        }
    }

    private mutating func replaceChild(_ child: UUID, with other: UUID) {
        if let parent = parent(of: child),
           case .split(let vertical, let ratio, let a, let b) = nodes[parent] {
            nodes[parent] = .split(vertical: vertical, ratio: ratio,
                                   first: child == a ? other : a, second: child == b ? other : b)
        } else {
            rootID = other
        }
    }

    public mutating func select(_ window: String) {
        guard let id = node(for: window), case .tabs(let tabs, _) = nodes[id] else { return }
        nodes[id] = .tabs(tabs, active: window)
    }

    /// Moves `window` to the slot currently occupied by `target` in the same tab group.
    public mutating func moveTab(_ window: String, to target: String) {
        guard window != target,
              let id = node(for: window),
              case .tabs(var tabs, let active) = nodes[id],
              let from = tabs.firstIndex(of: window),
              let to = tabs.firstIndex(of: target) else { return }
        tabs.remove(at: from)
        tabs.insert(window, at: to)
        nodes[id] = .tabs(tabs, active: active)
    }

    public mutating func resize(_ node: UUID, ratio: Double) {
        guard ratio.isFinite, case .split(let vertical, _, let a, let b) = nodes[node] else { return }
        nodes[node] = .split(vertical: vertical, ratio: min(0.95, max(0.05, ratio)), first: a, second: b)
    }

    /// Reconnect saved IDs in one pass, including swaps. Unmapped windows keep
    /// their IDs and have priority over duplicates in a partial match.
    public mutating func remap(_ mapping: [String: String]) {
        guard !mapping.isEmpty else { return }
        let oldIDs = ids
        var used = Set(oldIDs.filter { mapping[$0] == nil || mapping[$0] == $0 })
        for old in oldIDs {
            guard let new = mapping[old], old != new else { continue }
            if !used.insert(new).inserted { remove(old) }
        }
        for id in nodes.keys {
            guard case .tabs(let tabs, let active) = nodes[id] else { continue }
            nodes[id] = .tabs(tabs.map { mapping[$0] ?? $0 }, active: mapping[active] ?? active)
        }
    }

    /// Check persisted data before walking it. In particular a cycle would make
    /// a user-edited or corrupt file hang the menu-bar app on launch.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        rootID = try values.decodeIfPresent(UUID.self, forKey: .rootID)
        nodes = try values.decode([UUID: Node].self, forKey: .nodes)
        var visited: Set<UUID> = []
        var windows: Set<String> = []
        var stack = rootID.map { [$0] } ?? []
        let invalid = DecodingError.dataCorruptedError(
            forKey: .nodes, in: values, debugDescription: "Invalid window layout"
        )
        while let id = stack.popLast() {
            guard visited.insert(id).inserted, let node = nodes[id] else { throw invalid }
            switch node {
            case .tabs(let tabs, let active):
                guard tabs.contains(active), tabs.allSatisfy({ windows.insert($0).inserted }) else {
                    throw invalid
                }
            case .split(_, let ratio, let a, let b):
                guard ratio > 0 && ratio < 1 else { throw invalid }
                stack.append(a)
                stack.append(b)
            }
        }
        guard visited.count == nodes.count else { throw invalid }
    }
}
