import AppKit
import MeldCore

struct GroupFrame: Equatable {
    static let rim: CGFloat = 6
    static let header: CGFloat = 38
    static let gutter: CGFloat = 9
    let outer: CGRect
    let strip: CGRect
    let content: CGRect
    let pair: [String]?
    let divider: CGRect?
    let panes: [String: CGRect]

    func overlapsHeader(_ frame: CGRect) -> Bool {
        frame.maxY > strip.minY + 0.5 && frame.minY < strip.maxY &&
            frame.maxX > strip.minX && frame.minX < strip.maxX
    }

    init(tile: LayoutTile, group: WindowGroup?) {
        let outer = tile.frame
        self.outer = outer
        strip = CGRect(x: outer.minX + Self.rim, y: outer.maxY - Self.header,
                       width: outer.width - 2 * Self.rim, height: Self.header - 4)
        let content = Self.content(in: outer)
        self.content = content
        let pair = group?.visiblePair(in: tile)
        self.pair = pair
        var frames = [String: CGRect]()
        if let pair {
            let available = content.width - Self.gutter
            let ratio = min(0.85, max(0.15, group?.split ?? 0.5))
            let offset = (ratio * available).rounded()
            let (left, remaining) = content.divided(atDistance: offset, from: .minXEdge)
            let (center, right) = remaining.divided(atDistance: Self.gutter, from: .minXEdge)
            divider = center
            for id in tile.windows { frames[id] = id == pair[0] ? left : right }
        } else {
            divider = nil
            for id in tile.windows { frames[id] = content }
        }
        panes = frames
    }

    static func content(in frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + rim, y: frame.minY + rim, width: frame.width - 2 * rim,
               height: frame.height - header - rim)
    }

    static func enclosing(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX - rim, y: frame.minY - rim, width: frame.width + 2 * rim,
               height: frame.height + header + rim)
    }

    static func fit(_ frame: CGRect, inside canvas: CGRect, minimum: CGSize = .zero) -> CGRect {
        let w = min(canvas.width, max(frame.size.width, minimum.width, 300))
        let h = min(canvas.height, max(frame.size.height, minimum.height, 170))
        return CGRect(x: max(canvas.minX, min(frame.origin.x, canvas.maxX - w)).rounded(),
                      y: max(canvas.minY, min(frame.origin.y, canvas.maxY - h)).rounded(),
                      width: w.rounded(), height: h.rounded())
    }
}
