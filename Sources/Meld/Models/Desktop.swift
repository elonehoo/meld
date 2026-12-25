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
        ("com.apple.Safari", "Safari"), ("com.apple.finder", "访达"),
        ("com.apple.Notes", "备忘录"), ("com.apple.Terminal", "终端")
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
    var space = Workspace()
    var references = [String: Reference]()

    mutating func reconnect(_ windows: [ManagedWindow]) {
        let mapping = Reference.matches(references, windows: windows)
        for (old, new) in mapping { references[new] = references.removeValue(forKey: old) }
        space.reconnect(mapping)
    }

    mutating func remember(_ windows: [ManagedWindow]) {
        let keys = Set(space.state.ids + space.views.values.flatMap { $0.state.ids })
        references = references.filter { keys.contains($0.key) }
        for window in windows where keys.contains(window.id) {
            references[window.id] = Reference(window)
        }
    }

    static var example: Desktop {
        var desk = Desktop()
        let ids = ManagedWindow.examples.map(\.id)
        desk.space.change(record: false) { state in
            state = ViewState(layout: Preset.left.make(Array(ids.prefix(3))))
            state.layout.dock(ids[3], at: .center, beside: state.layout.node(for: ids[0]))
            state.layout.select(ids[0])
        }
        return desk
    }
}

struct Options: Codable, Equatable {
    var gap = 10.0
    var docking = true
    var requireOption = false
    var gestures = true
    var doubleClick = true
    var frameDrag = true
    var previews = false
    var keys = true
    var alternate = false
    var restore = true
    var excluded = Set<String>()
    /// Optional so preferences saved by an earlier version still load.
    var pictures: Bool?
    var prefix: String { alternate ? "⌃⌥⌘" : "⌃⌥" }
}

enum Page: String, CaseIterable, Identifiable {
    case layout = "窗口布局"
    case saved = "已存视图"
    case keys = "快捷键"
    case preferences = "偏好设置"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .layout: return "rectangle.split.2x1"
        case .saved: return "bookmark"
        case .keys: return "keyboard"
        case .preferences: return "gearshape"
        }
    }
}
