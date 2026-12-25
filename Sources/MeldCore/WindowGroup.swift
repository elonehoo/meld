import CoreGraphics
import Foundation

/// A single merged window container. Placement is stored in normalized [0, 1]
/// coordinates of the display's usable canvas (AppKit bottom-left origin).
public struct WindowGroup: Identifiable, Codable, Equatable {
    public let id: UUID
    public var windows: [String]
    public var active: String
    public var frame: CGRect?
    public var zoomed: Bool
    public var pair: [String]?
    public var split: Double?

    public init(id: UUID = UUID(), windows: [String], active: String? = nil,
                frame: CGRect? = nil, zoomed: Bool = false,
                pair: [String]? = nil, split: Double? = nil) {
        self.id = id
        var seen = Set<String>()
        let unique = windows.filter { seen.insert($0).inserted }
        self.windows = unique
        self.active = active.flatMap { unique.contains($0) ? $0 : nil } ?? unique.first ?? ""
        self.frame = frame
        self.zoomed = zoomed
        self.pair = pair
        self.split = split
    }

    public func visiblePair(in visibleWindows: [String], active: String) -> [String]? {
        guard split != nil, visibleWindows.count > 1 else { return nil }
        var result = (pair ?? []).filter(visibleWindows.contains)
        if result.count != 2 || result.first == result.last {
            guard let next = visibleWindows.first(where: { $0 != active }) else { return nil }
            return [active, next]
        }
        if !result.contains(active) { result[1] = active }
        return result
    }

    public mutating func select(_ window: String) {
        guard windows.contains(window) else { return }
        active = window
        if let pair, pair.count == 2, !pair.contains(window) {
            self.pair = windows.filter { $0 == pair[0] || $0 == window }
        }
    }

    /// Moves `window` to the slot currently occupied by `target` in this group.
    public mutating func moveTab(_ window: String, to target: String) {
        guard window != target,
              let from = windows.firstIndex(of: window),
              let to = windows.firstIndex(of: target) else { return }
        windows.remove(at: from)
        windows.insert(window, at: to)
        if let pair, pair.count == 2 {
            let ordered = windows.filter(pair.contains)
            if ordered.count == 2 { self.pair = ordered }
        }
    }

    public mutating func place(_ rect: CGRect, in bounds: CGRect) {
        guard Self.valid(bounds), Self.valid(rect) else { return }
        let w = min(rect.width, bounds.width)
        let h = min(rect.height, bounds.height)
        frame = CGRect(
            x: max(0, min(bounds.width - w, rect.minX - bounds.minX)) / bounds.width,
            y: max(0, min(bounds.height - h, rect.minY - bounds.minY)) / bounds.height,
            width: w / bounds.width,
            height: h / bounds.height
        )
    }

    public func placed(in bounds: CGRect) -> CGRect? {
        guard let f = frame, Self.valid(f), Self.valid(bounds),
              f.minX >= 0, f.minY >= 0, f.maxX <= 1.00001, f.maxY <= 1.00001 else { return nil }
        let rect = CGRect(
            x: (bounds.minX + f.minX * bounds.width).rounded(),
            y: (bounds.minY + f.minY * bounds.height).rounded(),
            width: (f.width * bounds.width).rounded(),
            height: (f.height * bounds.height).rounded()
        )
        return Self.valid(rect) ? rect : nil
    }

    public static func valid(_ r: CGRect) -> Bool {
        !r.isInfinite && r.minX.isFinite && r.minY.isFinite && r.maxX.isFinite &&
            r.maxY.isFinite && r.size.width > 0 && r.size.height > 0
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        windows = try values.decode([String].self, forKey: .windows)
        active = try values.decode(String.self, forKey: .active)
        frame = try values.decodeIfPresent(CGRect.self, forKey: .frame)
        zoomed = try values.decodeIfPresent(Bool.self, forKey: .zoomed) ?? false
        pair = try values.decodeIfPresent([String].self, forKey: .pair)
        split = try values.decodeIfPresent(Double.self, forKey: .split)
        var seen = Set<String>()
        guard windows.count >= 2,
              windows.allSatisfy({ seen.insert($0).inserted }),
              windows.contains(active) else {
            throw DecodingError.dataCorruptedError(
                forKey: .windows, in: values, debugDescription: "Invalid window group"
            )
        }
        if let split, !(split.isFinite && split > 0 && split < 1) {
            throw DecodingError.dataCorruptedError(
                forKey: .split, in: values, debugDescription: "Invalid split ratio"
            )
        }
    }
}

/// Display-space projection of a `WindowGroup` shared by the live desktop
/// arrangement and the Control Center preview.
public struct ProjectedGroup: Identifiable, Equatable {
    public let id: UUID
    public let frame: CGRect
    public let windows: [String]
    public let active: String
    public let pair: [String]?
    public let split: Double?
    public let zoomed: Bool

    public init(id: UUID, frame: CGRect, windows: [String], active: String,
                pair: [String]?, split: Double?, zoomed: Bool) {
        self.id = id
        self.frame = frame
        self.windows = windows
        self.active = active
        self.pair = pair
        self.split = split
        self.zoomed = zoomed
    }
}
