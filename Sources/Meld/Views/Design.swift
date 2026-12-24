import AppKit
import SwiftUI
import MeldCore

extension Color {
    static let iris = Color(nsColor: NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(srgbRed: 0.68, green: 0.62, blue: 1, alpha: 1)
        }
        return NSColor(srgbRed: 0.35, green: 0.25, blue: 0.86, alpha: 1)
    })
    static let violet = Color(red: 0.38, green: 0.29, blue: 0.9)
}

struct MaterialSidebar: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct CapsuleAction: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 14).frame(height: 32)
            .foregroundStyle(primary ? Color.white : Color.primary)
            .background {
                Capsule().fill(primary ? Color.violet : Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.07), radius: 2, y: 1)
                Capsule().strokeBorder(.primary.opacity(0.10), lineWidth: 0.8)
            }
            .opacity(configuration.isPressed ? 0.65 : 1)
            .contentShape(Capsule())
    }
}

struct IconButton: View {
    let name: String
    let help: String
    var size: CGFloat = 28
    let action: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 13, weight: .medium))
                .frame(width: size, height: size).contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 7).fill(.primary.opacity(over ? 0.08 : 0)))
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help).onHover { over = $0 }
    }
}

struct AppIcon: View {
    let app: String
    let size: CGFloat
    private static let cache = NSCache<NSString, NSImage>()

    var body: some View {
        if let icon = Self.icon(app) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Image(systemName: "macwindow").font(.system(size: size * 0.6)).frame(width: size, height: size)
        }
    }

    static func icon(_ bundle: String) -> NSImage? {
        if let icon = cache.object(forKey: bundle as NSString) { return icon }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(icon, forKey: bundle as NSString)
        return icon
    }
}

extension Preset {
    var name: String {
        switch self {
        case .grid: return "网格"
        case .left: return "主窗在左"
        case .right: return "主窗在右"
        case .columns: return "左右平铺"
        case .rows: return "上下平铺"
        case .tabs: return "标签组"
        }
    }
}

struct Miniature: View {
    let state: ViewState
    var gap: CGFloat = 2
    var apps: [String: String] = [:]
    var body: some View {
        GeometryReader { geo in
            let result = state.layout.render(in: CGRect(origin: .zero, size: geo.size), zoom: state.zoom, hidden: state.outsideFrame, gap: gap)
            ForEach(result.tiles) { tile in
                let rect = tile.frame
                RoundedRectangle(cornerRadius: min(gap, rect.height/4, rect.width/4))
                    .fill(.foreground.opacity(tile.active == ViewState.desktop ? 0.15 : 0.25))
                    .overlay {
                        if let app = apps[tile.active], min(rect.width, rect.height) > 17 {
                            AppIcon(app: app, size: min(34, min(rect.width, rect.height) * 0.74))
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: gap)
                            .strokeBorder(.foreground.opacity(0.78), lineWidth: 1.2)
                    }
                    .overlay(alignment: .topLeading) {
                        if tile.windows.count > 1 {
                            HStack(spacing: 1.5) {
                                ForEach(tile.windows.prefix(3), id: \.self) { _ in
                                    RoundedRectangle(cornerRadius: 1).fill(.foreground.opacity(0.85))
                                        .frame(height: 2.5)
                                }
                            }.padding(3)
                        }
                    }
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: geo.size.height - rect.midY)
            }
        }
    }
}

struct PresetButton: View {
    let preset: Preset
    let selected: Bool
    var action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                let count = preset == .grid ? 4 : (preset == .left || preset == .right ? 3 : 2)
                Miniature(state: ViewState(layout: preset.make((0..<count).map(String.init))))
                    .frame(width: 35, height: 23)
                    .foregroundStyle(selected || hovered ? Color.iris : .secondary)
                Text(preset.name).font(.system(size: 12, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? Color.iris : .primary)
            }
            .frame(maxWidth: .infinity).frame(height: 74)
            .background {
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                shape.fill(selected ? Color.iris.opacity(0.09) : Color.primary.opacity(hovered ? 0.06 : 0.02))
                shape.strokeBorder(selected ? Color.iris.opacity(0.82) : Color.primary.opacity(scheme == .dark ? 0.14 : 0.09),
                                   lineWidth: selected ? 1.5 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
    }
}

/// An original desktop backdrop drawn at the current preview resolution.
struct Dusk: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            func color(_ n: Int) -> Color {
                Color(red: Double(n >> 16) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
            }
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [color(0x382eb5), color(0x8573fc), color(0xeca9da), color(0xffbd95)]),
                startPoint: point(0.1, 0.96), endPoint: point(0.8, 0.05)))
            func wave(_ start: CGFloat, _ a: CGPoint, _ b: CGPoint, _ end: CGFloat, _ colors: [Int],
                      _ from: CGPoint, _ to: CGPoint) {
                var path = Path()
                path.move(to: point(-0.04, start))
                path.addCurve(to: point(1.05, end), control1: a, control2: b)
                path.addLine(to: point(1.05, 1.1))
                path.addLine(to: point(-0.04, 1.1))
                path.closeSubpath()
                ctx.fill(path, with: .linearGradient(Gradient(colors: colors.map(color)), startPoint: from, endPoint: to))
            }
            wave(0.08, point(0.44, -0.36), point(0.28, 1.43), 0.05,
                 [0x9ec8ff, 0x6664ed, 0xb36cfb], point(0.02, 0.05), point(0.85, 0.68))
            wave(0.72, point(0.46, -0.1), point(0.60, 0.96), 0.19,
                 [0x4933bf, 0xa772fa, 0xff97c3, 0xffc594], point(0.10, 0.9), point(1, 0.36))
            wave(0.31, point(0.47, 1.25), point(0.45, 0.26), 0.61,
                 [0x4570ff, 0x332199, 0x713fd5, 0xda61d3], point(0, 0.34), point(1, 0.76))
            wave(0.89, point(0.49, 1.58), point(0.53, 0.12), 0.73,
                 [0x160e6e, 0x7351fc, 0xff89c8], point(0.58, 1), point(0.79, 0.40))
            wave(1.2, point(0.56, 1.1), point(0.69, 0.33), 0.95,
                 [0x1e167d, 0x6934bc, 0xe661ac], point(0.48, 0.93), point(0.92, 0.54))
        }
    }
}
