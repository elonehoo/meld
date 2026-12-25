import AppKit
import CryptoKit
import MeldCore

struct Display: Identifiable, Equatable {
    let id: String
    let name: String
    let frame: CGRect
    let usable: CGRect

    @MainActor static func current() -> [Display] {
        NSScreen.screens.enumerated().map { index, screen in
            let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            let uuid = number.flatMap { CGDisplayCreateUUIDFromDisplayID($0)?.takeRetainedValue() }
            let key = uuid.map { CFUUIDCreateString(nil, $0) as String } ?? "screen-\(index)"
            return Display(id: key, name: screen.localizedName, frame: screen.frame, usable: screen.visibleFrame)
        }
    }

    static let example = Display(id: "example", name: "演示桌面", frame: CGRect(x: 0, y: 0, width: 1440, height: 850),
                                 usable: CGRect(x: 0, y: 0, width: 1440, height: 850))
}

extension Array where Element == Display {
    func owner(of rect: CGRect) -> Display? {
        func area(_ screen: Display) -> CGFloat {
            let visible = screen.frame.intersection(rect)
            return visible.isNull ? 0 : visible.width * visible.height
        }
        return self.max(by: { area($0) < area($1) })
    }

    /// Where a window can wait without being seen. macOS pulls a window back
    /// unless a point of it stays on a display, and always keeps the title bar
    /// above the bottom edge. Leave that sliver in the bottom corner where the
    /// rest of the window covers the least of a neighbouring display.
    func parking(for rect: CGRect, from home: Display) -> CGRect {
        let title: CGFloat = 40
        var best = (cost: CGFloat.infinity, rect: rect)
        for display in [home] + filter({ $0 != home }) {
            let frame = display.frame
            for x in [frame.maxX - 1, frame.minX - rect.width + 1] {
                let spot = CGRect(x: x, y: frame.minY + 1 - rect.height, width: rect.width, height: rect.height)
                let seen = spot.offsetBy(dx: 0, dy: title)
                let cost = reduce(CGFloat.zero) { sum, other in
                    let part = other.frame.intersection(seen)
                    return part.isNull ? sum : sum + part.width * part.height
                }
                // Another display may use a different scale. Only go there
                // when both corners of this one are next to a neighbour.
                if cost < best.cost { best = (cost, spot) }
            }
        }
        return best.rect
    }
}

extension ManagedWindow {
    static let examples: [ManagedWindow] = [
        ("com.apple.Safari", "Safari"), ("com.apple.Notes", "备忘录"),
        ("com.apple.Terminal", "终端"), ("com.apple.finder", "访达")
    ].map { id, name in
        ManagedWindow(id: id, pid: 0, bundleID: id, appName: name, title: name, frame: Display.example.usable,
                      minimized: false, onScreen: true)
    }

    var label: String { title.isEmpty || title == appName ? appName : "\(appName) · \(title)" }
}

struct Reference: Codable, Equatable {
    let app: String
    let titleDigest: Data
    init(_ window: ManagedWindow) {
        app = window.bundleID
        titleDigest = Data(SHA256.hash(data: Data(window.title.utf8)))
    }

    // Reconnect only unique matches. Do not rearrange an unrelated window just
    // because it belongs to the same app as a document that is now closed.
    static func matches(_ known: [String: Reference], windows: [ManagedWindow]) -> [String: String] {
        let current = Set(windows.map(\.id))
        let available = windows.filter { known[$0.id] == nil }
        var mapping: [String: String] = [:]
        for (old, ref) in known where !current.contains(old) {
            let candidates = available.filter { $0.bundleID == ref.app && Reference($0) == ref }
            if candidates.count == 1 && known.values.filter({ $0 == ref }).count == 1 {
                mapping[old] = candidates[0].id
            }
        }
        return mapping
    }
}

struct Desktop: Codable, Equatable {
    var state = GroupState()
    var references = [String: Reference]()

    mutating func reconnect(_ windows: [ManagedWindow]) {
        let mapping = Reference.matches(references, windows: windows)
        for (old, new) in mapping { references[new] = references.removeValue(forKey: old) }
        state.reconnect(mapping)
    }

    mutating func remember(_ windows: [ManagedWindow]) {
        let keys = Set(state.ids)
        references = references.filter { keys.contains($0.key) }
        for window in windows where keys.contains(window.id) {
            references[window.id] = Reference(window)
        }
    }

    static var example: Desktop {
        var desk = Desktop()
        let ids = ManagedWindow.examples.map(\.id)
        let canvas = Display.example.usable.insetBy(dx: 10, dy: 10)
        let frame = canvas.insetBy(dx: canvas.width * 0.11, dy: canvas.height * 0.08)
        desk.state.merge(Array(ids.prefix(3)), frame: frame, in: canvas)
        return desk
    }
}

struct Options: Codable, Equatable {
    var dragMerge = true
    var requireOption = false
    var gestures = true
    var previews = false
    var restore = true
    var excluded = Set<String>()
    /// Optional so preferences saved by an earlier version still load.
    var pictures: Bool?

    init() {}

    private enum CodingKeys: String, CodingKey {
        case dragMerge, docking, requireOption, gestures, previews, restore, excluded, pictures
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try values.decodeIfPresent(Bool.self, forKey: .dragMerge) {
            dragMerge = value
        } else {
            dragMerge = try values.decodeIfPresent(Bool.self, forKey: .docking) ?? true
        }
        requireOption = try values.decodeIfPresent(Bool.self, forKey: .requireOption) ?? false
        gestures = try values.decodeIfPresent(Bool.self, forKey: .gestures) ?? true
        previews = try values.decodeIfPresent(Bool.self, forKey: .previews) ?? false
        restore = try values.decodeIfPresent(Bool.self, forKey: .restore) ?? true
        excluded = try values.decodeIfPresent(Set<String>.self, forKey: .excluded) ?? []
        pictures = try values.decodeIfPresent(Bool.self, forKey: .pictures)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(dragMerge, forKey: .dragMerge)
        try values.encode(requireOption, forKey: .requireOption)
        try values.encode(gestures, forKey: .gestures)
        try values.encode(previews, forKey: .previews)
        try values.encode(restore, forKey: .restore)
        try values.encode(excluded, forKey: .excluded)
        try values.encodeIfPresent(pictures, forKey: .pictures)
    }
}

enum Page: String, CaseIterable, Identifiable {
    case groups = "窗口组"
    case preferences = "偏好设置"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .groups: return "square.on.square"
        case .preferences: return "gearshape"
        }
    }
}
