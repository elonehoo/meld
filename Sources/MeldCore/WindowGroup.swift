import Foundation
import CoreGraphics

/// The placement is in units of the display's usable rectangle, in AppKit
/// coordinates. A missing placement keeps the group attached to its split.
public struct WindowGroup: Codable, Equatable {
    public var frame: CGRect?
    public var pair: [String]?
    public var split: Double?

    public init() {}

    public func visiblePair(in tile: LayoutTile) -> [String]? {
        guard split != nil, tile.windows.count > 1 else { return nil }
        var result = (pair ?? []).filter(tile.windows.contains)
        if result.count != 2 || result.first == result.last {
            guard let next = tile.windows.first(where: { $0 != tile.active }) else { return nil }
            return [tile.active, next]
        }
        if !result.contains(tile.active) { result[1] = tile.active }
        return result
    }

    public mutating func place(_ rect: CGRect, in bounds: CGRect) {
        guard Self.valid(bounds), Self.valid(rect) else { return }
        let w = min(rect.width, bounds.width)
        let h = min(rect.height, bounds.height)
        frame = CGRect(x: max(0, min(bounds.width - w, rect.minX - bounds.minX)) / bounds.width,
                       y: max(0, min(bounds.height - h, rect.minY - bounds.minY)) / bounds.height,
                       width: w / bounds.width, height: h / bounds.height)
    }

    public func placed(in bounds: CGRect) -> CGRect? {
        guard let f = frame, Self.valid(f), Self.valid(bounds),
              f.minX >= 0, f.minY >= 0, f.maxX <= 1.00001, f.maxY <= 1.00001 else { return nil }
        let rect = CGRect(x: (bounds.minX + f.minX * bounds.width).rounded(),
                          y: (bounds.minY + f.minY * bounds.height).rounded(),
                          width: (f.width * bounds.width).rounded(), height: (f.height * bounds.height).rounded())
        return Self.valid(rect) ? rect : nil
    }

    private static func valid(_ r: CGRect) -> Bool {
        !r.isInfinite && r.minX.isFinite && r.minY.isFinite && r.maxX.isFinite &&
            r.maxY.isFinite && r.size.width > 0 && r.size.height > 0
    }
}

extension ViewState {
    public mutating func editGroup(_ id: UUID, _ update: (inout WindowGroup) -> Void) {
        guard layout.children(of: id).isEmpty, layout.windows(in: id).count >= 2 else { return }
        var group = groups?[id] ?? WindowGroup()
        update(&group)
        if groups == nil { groups = [:] }
        groups?[id] = group == WindowGroup() ? nil : group
        if groups?.isEmpty == true { groups = nil }
    }

    /// Both the desktop and the miniature use the same projection. Focusing a
    /// group temporarily uses the full canvas, preserving its normal placement.
    public func project(in bounds: CGRect, hidden: Set<String> = [], gap: CGFloat = 8) -> LayoutResult {
        let base = layout.render(in: bounds, zoom: zoom, hidden: hidden, gap: gap)
        guard let groups, zoom == nil, selection == nil else { return base }
        var frames = base.frames
        var moved = [CGRect]()
        var old = [CGRect]()
        let tiles = base.tiles.map { tile -> LayoutTile in
            guard let frame = groups[tile.id]?.placed(in: bounds), frame != tile.frame else { return tile }
            frames[tile.id] = frame
            moved.append(frame)
            old.append(tile.frame)
            return LayoutTile(id: tile.id, frame: frame, windows: tile.windows, active: tile.active)
        }
        // Do not leave an invisible resize control over a detached window or
        // along the vacant edge of its previous slot.
        let seams = base.seams.filter { seam in
            !moved.contains { $0.intersects(seam.frame) } &&
            !old.contains { $0.insetBy(dx: -0.5, dy: -0.5).intersects(seam.frame) }
        }
        return LayoutResult(tiles: tiles, seams: seams, frames: frames)
    }
}
