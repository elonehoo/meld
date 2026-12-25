import CoreGraphics
import Foundation

/// All merged window groups on a single display. Each group owns its own
/// floating frame, tab order, active tab, and optional side-by-side split.
public struct GroupState: Codable, Equatable {
    public private(set) var groups: [WindowGroup] = []

    public init(groups: [WindowGroup] = []) {
        self.groups = groups
        normalize()
    }

    public var ids: [String] { groups.flatMap(\.windows) }

    public func group(id: UUID) -> WindowGroup? {
        groups.first { $0.id == id }
    }

    public func group(containing window: String) -> WindowGroup? {
        groups.first { $0.windows.contains(window) }
    }

    public func groupID(for window: String) -> UUID? {
        group(containing: window)?.id
    }

    /// Merge 2+ ordered windows into one group. Reuses an existing group when
    /// all of its members are included in this selection; otherwise extracts
    /// selected windows from any prior groups (dissolving groups left with < 2).
    @discardableResult
    public mutating func merge(_ ordered: [String], frame: CGRect? = nil, in bounds: CGRect? = nil) -> UUID? {
        var seen = Set<String>()
        let unique = ordered.filter { seen.insert($0).inserted }
        guard unique.count >= 2, let first = unique.first else { return nil }

        let anchor = groups.firstIndex { $0.windows.contains(first) && seen.isSuperset(of: $0.windows) }
            ?? groups.firstIndex { seen.isSuperset(of: $0.windows) }
        let anchorID = anchor.map { groups[$0].id }

        if let index = anchor {
            let keepFrame = groups[index].windows.contains(first) && groups[index].frame != nil
            let existingID = groups[index].id
            let existingFrame = keepFrame ? groups[index].frame : nil
            let existingPair = groups[index].pair
            let existingSplit = groups[index].split
            for id in unique { remove(id, keeping: existingID) }
            if let current = groups.firstIndex(where: { $0.id == existingID }) {
                var updated = WindowGroup(
                    id: existingID,
                    windows: unique,
                    active: first,
                    frame: existingFrame,
                    zoomed: false,
                    pair: existingPair,
                    split: existingSplit
                )
                if updated.frame == nil, let frame, let bounds {
                    updated.place(frame, in: bounds)
                }
                groups[current] = updated
            }
            normalize()
            return anchorID
        }

        for id in unique { remove(id) }
        var created = WindowGroup(windows: unique, active: first)
        if let frame, let bounds { created.place(frame, in: bounds) }
        groups.append(created)
        normalize()
        return created.id
    }

    /// Attach `window` to the group containing `target`, or create a new
    /// `[target, window]` group if `target` is floating. Selects `window`.
    @discardableResult
    public mutating func attach(_ window: String, to target: String,
                                frame: CGRect? = nil, in bounds: CGRect? = nil) -> UUID? {
        guard window != target else { return nil }
        if let targetIndex = groups.firstIndex(where: { $0.windows.contains(target) }) {
            let targetID = groups[targetIndex].id
            if groups[targetIndex].windows.contains(window) {
                groups[targetIndex].select(window)
                normalize()
                return targetID
            }
            remove(window, keeping: targetID)
            if let index = groups.firstIndex(where: { $0.id == targetID }) {
                groups[index].windows.append(window)
                groups[index].select(window)
            }
            normalize()
            return targetID
        }
        remove(window)
        var created = WindowGroup(windows: [target, window], active: window)
        if let frame, let bounds { created.place(frame, in: bounds) }
        groups.append(created)
        normalize()
        return created.id
    }

    public mutating func remove(_ window: String) {
        remove(window, keeping: nil)
        normalize()
    }

    private mutating func remove(_ window: String, keeping preserved: UUID?) {
        for index in groups.indices.reversed() {
            if groups[index].id == preserved { continue }
            guard let slot = groups[index].windows.firstIndex(of: window) else { continue }
            groups[index].windows.remove(at: slot)
            if groups[index].windows.count < 2 {
                groups.remove(at: index)
            } else if groups[index].active == window {
                let next = groups[index].windows[min(slot, groups[index].windows.count - 1)]
                groups[index].active = next
            }
        }
    }

    public mutating func dissolve(_ id: UUID) {
        groups.removeAll { $0.id == id }
    }

    public mutating func clear() {
        groups.removeAll()
    }

    public mutating func select(_ window: String) {
        guard let index = groups.firstIndex(where: { $0.windows.contains(window) }) else { return }
        groups[index].select(window)
        normalize()
    }

    public mutating func moveTab(_ window: String, to target: String) {
        guard let index = groups.firstIndex(where: { $0.windows.contains(window) && $0.windows.contains(target) }) else {
            return
        }
        groups[index].moveTab(window, to: target)
        normalize()
    }

    public mutating func editGroup(_ id: UUID, _ update: (inout WindowGroup) -> Void) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        update(&groups[index])
        normalize()
    }

    /// Reconnect saved IDs in one pass, including swaps. Unmapped windows keep
    /// their IDs and have priority over duplicates in a partial match.
    public mutating func reconnect(_ mapping: [String: String]) {
        guard !mapping.isEmpty else { return }
        let oldIDs = ids
        var used = Set(oldIDs.filter { mapping[$0] == nil || mapping[$0] == $0 })
        for index in groups.indices {
            var remapped = [String]()
            for old in groups[index].windows {
                let new = mapping[old] ?? old
                if old == new {
                    remapped.append(old)
                } else if used.insert(new).inserted {
                    remapped.append(new)
                }
            }
            groups[index].windows = remapped
            let active = mapping[groups[index].active] ?? groups[index].active
            groups[index].active = remapped.contains(active) ? active : (remapped.first ?? "")
            groups[index].pair = groups[index].pair?.map { mapping[$0] ?? $0 }
        }
        normalize()
    }

    public mutating func normalize() {
        var claimed = Set<String>()
        var kept = [WindowGroup]()
        for var group in groups {
            group.windows = group.windows.filter { claimed.insert($0).inserted }
            guard group.windows.count >= 2 else { continue }
            if !group.windows.contains(group.active) {
                group.active = group.windows[0]
            }
            if let f = group.frame,
               !(WindowGroup.valid(f) && f.minX >= 0 && f.minY >= 0 && f.maxX <= 1.00001 && f.maxY <= 1.00001) {
                group.frame = nil
            }
            if let pair = group.pair {
                if pair.count != 2 || !Set(group.windows).isSuperset(of: pair) || pair[0] == pair[1] {
                    group.pair = nil
                    group.split = nil
                } else if !pair.contains(group.active) {
                    group.pair = group.windows.filter { $0 == pair[0] || $0 == group.active }
                }
            }
            if let split = group.split {
                if !split.isFinite {
                    group.split = nil
                    group.pair = nil
                } else {
                    group.split = min(0.85, max(0.15, split))
                }
            } else {
                group.pair = nil
            }
            kept.append(group)
        }
        groups = kept
    }

    public func project(in bounds: CGRect, visible: Set<String>) -> [ProjectedGroup] {
        guard WindowGroup.valid(bounds) else { return [] }
        return groups.compactMap { group in
            let shown = group.windows.filter(visible.contains)
            guard let first = shown.first else { return nil }
            let active = visible.contains(group.active) ? group.active : first
            let rect = group.zoomed ? bounds : (group.placed(in: bounds) ?? bounds)
            let pair = group.visiblePair(in: shown, active: active)
            let split = pair != nil ? group.split : nil
            return ProjectedGroup(
                id: group.id,
                frame: rect,
                windows: shown,
                active: active,
                pair: pair,
                split: split,
                zoomed: group.zoomed
            )
        }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try values.decode([WindowGroup].self, forKey: .groups)
        var seen = Set<String>()
        guard decoded.allSatisfy({ group in
            group.windows.allSatisfy { seen.insert($0).inserted }
        }) else {
            throw DecodingError.dataCorruptedError(
                forKey: .groups, in: values, debugDescription: "Duplicate window across groups"
            )
        }
        groups = decoded
        normalize()
    }
}
