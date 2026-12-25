import AppKit
import MeldCore

struct GroupFrame: Equatable {
    static let header: CGFloat = 38
    static let gutter: CGFloat = 9
    /// How far the pointer can be from an edge to take hold of it, outside
    /// the container and inside. macOS does the same for a single window.
    static let reach: CGFloat = 4
    static let hold: CGFloat = 3
    static let corner: CGFloat = 10
    /// The corners of an ordinary window.
    static let radius: CGFloat = if #available(macOS 26, *) { 17 } else { 10 }
    let outer: CGRect
    let strip: CGRect
    let content: CGRect
    let pair: [String]?
    let divider: CGRect?
    let panes: [String: CGRect]

    /// Where the pointer resizes the group. The edges of the apps are those of
    /// the container, and an app would take the pointer there for itself, so
    /// these areas lie above it. They cover no more of it than a window's own
    /// resize area does.
    var grips: [CGRect] {
        let area = outer.insetBy(dx: -Self.reach, dy: -Self.reach)
        let edge = Self.reach + Self.hold, corner = Self.reach + Self.corner
        let (width, height) = (area.width - 2 * corner, area.height - 2 * corner)
        var grips = [area.minX, area.maxX - corner].flatMap { x in
            [area.minY, area.maxY - corner].map { CGRect(x: x, y: $0, width: corner, height: corner) }
        }
        grips += [CGRect(x: area.minX, y: area.minY + corner, width: edge, height: height),
                  CGRect(x: area.maxX - edge, y: area.minY + corner, width: edge, height: height),
                  CGRect(x: area.minX + corner, y: area.minY, width: width, height: edge),
                  CGRect(x: area.minX + corner, y: area.maxY - edge, width: width, height: edge)]
        if let divider { grips.append(divider) }
        return grips
    }

    func overlapsHeader(_ frame: CGRect) -> Bool {
        frame.maxY > strip.minY + 0.5 && frame.minY < strip.maxY &&
            frame.maxX > strip.minX && frame.minX < strip.maxX
    }

    init(tile: LayoutTile, group: WindowGroup?) {
        let outer = tile.frame
        self.outer = outer
        let content = Self.content(in: outer)
        strip = CGRect(x: outer.minX, y: content.maxY, width: outer.width, height: Self.header)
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
        CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - header)
    }

    static func enclosing(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height + header)
    }

    static func fit(_ frame: CGRect, inside canvas: CGRect, minimum: CGSize = .zero) -> CGRect {
        let w = min(canvas.width, max(frame.size.width, minimum.width, 300))
        let h = min(canvas.height, max(frame.size.height, minimum.height, 170))
        return CGRect(x: max(canvas.minX, min(frame.origin.x, canvas.maxX - w)).rounded(),
                      y: max(canvas.minY, min(frame.origin.y, canvas.maxY - h)).rounded(),
                      width: w.rounded(), height: h.rounded())
    }
}
