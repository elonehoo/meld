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
}

struct Desktop: Codable, Equatable {
    var state = GroupState()
    var references = [String: Reference]()

    /// A scan can arrive before an app has reopened any of its windows. Keep
    /// missing slots intact and try again as new windows become available.
    @discardableResult
    mutating func reconnect(_ visible: [ManagedWindow], currentIDs: Set<String>? = nil,
                            managed: Set<String> = [], snapshots: [String: WindowSnapshot] = [:],
                            targets: [String: CGRect] = [:]) -> [String: String] {
        let visibleIDs = Set(visible.map(\.id))
        let present = currentIDs ?? visibleIDs
        let members = Set(state.ids)
        let missing = members.subtracting(present)
        guard !missing.isEmpty else { return [:] }
        let candidates = visible.filter { !members.contains($0.id) && !managed.contains($0.id) }
        guard !candidates.isEmpty else { return [:] }

        // A native tab switch has stronger evidence than an application match.
        // Minimized windows and windows on other Spaces still own their slots.
        let withCompanion = TabReplacement.eligibleMissing(in: state, currentIDs: visibleIDs)
            .filter(missing.contains)
        var mapping = TabReplacement.matches(missing: withCompanion, candidates: candidates,
                                             snapshots: snapshots, targets: targets)
        var taken = Set(mapping.values)
        // A stale reference on a different Space must not block the same
        // app from returning to a group whose other members are visible.
        let anchored = Set(withCompanion)
        let local = references.filter { anchored.contains($0.key) || visibleIDs.contains($0.key) }
        for group in state.groups {
            if group.windows.contains(where: present.contains), !group.windows.contains(where: visibleIDs.contains) {
                continue
            }
            for old in group.windows where missing.contains(old) && mapping[old] == nil {
                guard let ref = references[old] else { continue }
                let previous = snapshots[old]
                let options = candidates.filter {
                    $0.bundleID == ref.app && !taken.contains($0.id) &&
                        previous?.samePIDPeers.contains($0.id) != true
                }
                guard !options.isEmpty else { continue }
                let known = anchored.contains(old) ? local : references
                let exact = options.filter { Reference($0) == ref }
                let match: ManagedWindow
                if exact.count == 1, known.values.filter({ $0 == ref }).count == 1 {
                    match = exact[0]
                } else {
                    // Only use the app alone for a one-to-one match after a
                    // relaunch. Older versions also saved temporary pid:UUIDs.
                    guard options.count == 1, known.values.filter({ $0.app == ref.app }).count == 1,
                          visible.filter({ $0.bundleID == ref.app }).count == 1 else { continue }
                    let oldPID = previous?.pid ?? old.split(separator: ":").first.flatMap { pid_t($0) }
                    guard oldPID != options[0].pid || (previous == nil && old.contains("-")) else { continue }
                    match = options[0]
                }
                if previous?.pid == match.pid, !anchored.contains(old) { continue }
                mapping[old] = match.id
                taken.insert(match.id)
            }
        }
        guard !mapping.isEmpty else { return [:] }
        state.reconnect(mapping)
        remember(visible)
        return mapping
    }

    mutating func remember(_ windows: [ManagedWindow]) {
        let keys = Set(state.ids)
        references = references.filter { keys.contains($0.key) }
        for window in windows where keys.contains(window.id) && !window.withdrawn {
            if let existing = references[window.id], existing.app != window.bundleID { continue }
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
    var singleWindowInMissionControl = false
    var excluded = Set<String>()
    /// Optional so preferences saved by an earlier version still load.
    var pictures: Bool?

    init() {}

    private enum CodingKeys: String, CodingKey {
        case dragMerge, docking, requireOption, gestures, previews, restore, singleWindowInMissionControl, excluded, pictures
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
        singleWindowInMissionControl = try values.decodeIfPresent(Bool.self, forKey: .singleWindowInMissionControl) ?? false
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
        try values.encode(singleWindowInMissionControl, forKey: .singleWindowInMissionControl)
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
