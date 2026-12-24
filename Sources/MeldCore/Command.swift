import Foundation

/// Commands shared by the menu, global shortcuts and the meld:// URL scheme.
public enum MeldCommand: Equatable {
    case everything, zoomOut, zoomIn, back, forward
    case neighbour(DockEdge)
    case frameWindow, frameDesktop, toggleDesktop
    case view(Int), saveView(Int)
    case splitFinder, arrange, floatAll
    case settings(String?)
    case dock(DockEdge)
    case float, nextTab, previousTab, open

    public init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "meld",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/",
              let action = parts.host?.lowercased() else { return nil }

        // Reject duplicate parameters instead of silently acting on one of them.
        let query = parts.queryItems ?? []
        guard query.count <= 1 else { return nil }
        if let item = query.first {
            guard let value = item.value?.lowercased(), !value.isEmpty else { return nil }
            switch (action, item.name) {
            case ("view", "n"), ("save-view", "n"):
                guard value.utf8.count == 1, let n = Int(value), (1...9).contains(n) else { return nil }
                self = action == "view" ? .view(n) : .saveView(n)
            case ("neighbour", "dir"):
                switch value {
                case "left": self = .neighbour(.left)
                case "right": self = .neighbour(.right)
                case "up": self = .neighbour(.top)
                case "down": self = .neighbour(.bottom)
                default: return nil
                }
            case ("dock", "edge"):
                guard let edge = DockEdge(rawValue: value) else { return nil }
                self = .dock(edge)
            case ("settings", "pane"):
                guard value.utf8.count <= 32, value.first?.isLetter == true,
                      value.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-") }) else { return nil }
                self = .settings(value)
            default: return nil
            }
            return
        }

        switch action {
        case "open": self = .open
        case "everything": self = .everything
        case "zoom-out": self = .zoomOut
        case "zoom-in": self = .zoomIn
        case "back": self = .back
        case "forward": self = .forward
        case "frame-window": self = .frameWindow
        case "frame-desktop": self = .frameDesktop
        case "toggle-desktop": self = .toggleDesktop
        case "split-finder": self = .splitFinder
        case "arrange": self = .arrange
        case "float-all": self = .floatAll
        case "float": self = .float
        case "next-tab": self = .nextTab
        case "previous-tab": self = .previousTab
        case "settings": self = .settings(nil)
        default: return nil
        }
    }
}
