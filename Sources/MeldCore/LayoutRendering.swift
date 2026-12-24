import CoreGraphics
import Foundation

public struct LayoutTile: Identifiable, Equatable {
    public let id: UUID
    public let frame: CGRect
    public let windows: [String]
    public let active: String

    public init(id: UUID, frame: CGRect, windows: [String], active: String) {
        self.id = id
        self.frame = frame
        self.windows = windows
        self.active = active
    }
}

public struct LayoutSeam: Identifiable, Equatable {
    public let id: UUID
    public let frame: CGRect
    public let bounds: CGRect
    public let vertical: Bool
    /// Relative distance of the divider center from the left or bottom.
    public let ratio: Double

    public init(id: UUID, frame: CGRect, bounds: CGRect, vertical: Bool, ratio: Double) {
        self.id = id
        self.frame = frame
        self.bounds = bounds
        self.vertical = vertical
        self.ratio = ratio
    }
}

public struct LayoutResult: Equatable {
    public let tiles: [LayoutTile]
    public let seams: [LayoutSeam]
    public let frames: [UUID: CGRect]

    public init(tiles: [LayoutTile] = [], seams: [LayoutSeam] = [], frames: [UUID: CGRect] = [:]) {
        self.tiles = tiles
        self.seams = seams
        self.frames = frames
    }
}

extension Layout {
    /// Render without changing the tree or tab selection. If the last window in
    /// the zoomed subtree disappears, show the nearest nonempty ancestor.
    public func render(in bounds: CGRect, zoom: UUID? = nil,
                       hidden: Set<String> = [], gap: CGFloat = 8) -> LayoutResult {
        guard let rootID, !bounds.isEmpty, !bounds.isInfinite,
              bounds.minX.isFinite, bounds.minY.isFinite,
              bounds.width.isFinite, bounds.height.isFinite else { return LayoutResult() }

        let visible = visibleNodes(root: rootID, hiding: hidden)
        guard visible.contains(rootID) else { return LayoutResult() }
        var start = zoom ?? rootID
        while !visible.contains(start) {
            start = parent(of: start) ?? rootID
        }

        var frames: [UUID: CGRect] = [:]
        var tiles: [LayoutTile] = []
        var seams: [LayoutSeam] = []
        var stack = [(start, bounds)]
        while let (id, frame) = stack.popLast() {
            frames[id] = frame
            switch nodes[id] {
            case .tabs(let tabs, let active):
                let windows = tabs.filter { !hidden.contains($0) }
                if let first = windows.first {
                    tiles.append(LayoutTile(id: id, frame: frame, windows: windows,
                                            active: hidden.contains(active) ? first : active))
                }
            case .split(let vertical, let ratio, let a, let b):
                guard visible.contains(a), visible.contains(b) else {
                    stack.append((visible.contains(a) ? a : b, frame))
                    continue
                }
                let edge: CGRectEdge = vertical ? .minXEdge : .minYEdge
                let length = vertical ? frame.width : frame.height
                // A nested split may be smaller than the requested gap. Always
                // leave both children a share of the available space.
                let spacing = gap.isFinite ? min(max(gap, 0), length / 3) : 0
                let available = length - spacing
                let minimum = min(1, available / 2)
                let preferred = (length * CGFloat(ratio) - spacing / 2).rounded()
                let offset = min(max(minimum, preferred), available - minimum)
                let (first, rest) = frame.divided(atDistance: offset, from: edge)
                let (divider, second) = rest.divided(atDistance: spacing, from: edge)
                seams.append(LayoutSeam(id: id, frame: divider, bounds: frame,
                                        vertical: vertical, ratio: ratio))
                stack.append((b, second))
                stack.append((a, first))
            case nil:
                break
            }
        }
        return LayoutResult(tiles: tiles, seams: seams, frames: frames)
    }

    /// Visit children before their parent so a hidden subtree consumes neither
    /// space nor a divider, independently of how deeply it is nested.
    private func visibleNodes(root: UUID, hiding hidden: Set<String>) -> Set<UUID> {
        if hidden.isEmpty { return Set(nodes.keys) }
        var ordered: [UUID] = [root]
        var index = 0
        while index < ordered.count {
            ordered += children(of: ordered[index])
            index += 1
        }
        var visible = Set<UUID>()
        for id in ordered.reversed() {
            switch nodes[id] {
            case .tabs(let tabs, _) where tabs.contains(where: { !hidden.contains($0) }):
                visible.insert(id)
            case .split(_, _, let a, let b) where visible.contains(a) || visible.contains(b):
                visible.insert(id)
            default:
                break
            }
        }
        return visible
    }
}
