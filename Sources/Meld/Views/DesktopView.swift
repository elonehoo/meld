import SwiftUI
import MeldCore

private struct DropSite: Equatable {
    let window: String
    let target: String?
    let edge: DockEdge
    let frame: CGRect
}

struct DesktopView: View {
    let store: MeldStore
    @State private var drop: DropSite?
    @State private var dragging: String?
    @State private var selection: CGRect?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let floating = store.items.filter { !store.managed.contains($0.id) }
        let empty = store.managed.isEmpty
        let reserved = !floating.isEmpty && !empty ? 48.0 : 0
        GeometryReader { proxy in
            let bounds = CGRect(x: 18, y: 18 + reserved, width: max(0, proxy.size.width - 36),
                                height: max(0, proxy.size.height - 36 - reserved))
            let state = store.state
            let projection = state.project(in: bounds, hidden: store.hidden, gap: 9)
            let tiles = stacked(projection.tiles, state: state)
            ZStack {
                Dusk()
                if empty {
                    VStack(spacing: 13) {
                        HStack(spacing: -7) {
                            ForEach(floating.prefix(7)) { item in
                                AppIcon(app: item.bundleID, size: 53).shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                            }
                        }
                        Text(floating.isEmpty ? "当前没有可排列的窗口" : "\(floating.count) 个窗口正在浮动")
                            .font(.headline).foregroundStyle(.white)
                        if !floating.isEmpty {
                            Button("排列所有窗口") { store.arrange(.grid) }.buttonStyle(CapsuleAction())
                        }
                    }
                } else {
                    ForEach(projection.seams) { seam in
                        DividerHit(store: store, seam: seam, height: proxy.size.height)
                    }
                    ForEach(tiles) { tile in
                        let rect = tile.frame
                        let item = store.window(tile.active)
                        let split = SplitPreview(tile: tile, state: state)
                        let customFrame = state.groups?[tile.id]?.frame != nil
                        GlassPane(store: store, tile: tile, split: split, customFrame: customFrame)
                            .frame(width: rect.width, height: rect.height)
                            .opacity(dragging.map(tile.windows.contains) == true ? 0.45 : 1)
                            .contentShape(Rectangle())
                            .simultaneousGesture(DragGesture(minimumDistance: 6, coordinateSpace: .named("board"))
                                .onChanged { value in
                                    if selection != nil || (store.options.frameDrag && NSEvent.modifierFlags.contains([.command, .shift])) {
                                        let a = value.startLocation, b = value.location
                                        selection = CGRect(x: min(a.x, b.x), y: proxy.size.height - max(a.y, b.y),
                                                           width: abs(a.x-b.x), height: abs(a.y-b.y))
                                        dragging = nil
                                        drop = nil
                                        return
                                    }
                                    guard tile.active != ViewState.desktop else { return }
                                    let origin = CGPoint(x: value.startLocation.x - rect.minX,
                                                         y: value.startLocation.y - (proxy.size.height - rect.maxY))
                                    let source = dragging ?? split?.source(at: origin, in: tile) ?? tile.active
                                    dragging = source
                                    let point = CGPoint(x: value.location.x, y: proxy.size.height - value.location.y)
                                    drop = hit(point, window: source, bounds: bounds, tiles: tiles)
                                }
                                .onEnded { value in
                                    defer { dragging = nil; drop = nil; selection = nil }
                                    if let selection {
                                        store.frame(selection, projection: projection, activate: false)
                                    } else if let drop {
                                        store.dock(drop.window, edge: drop.edge, target: drop.target)
                                    } else if let dragging, !CGRect(origin: .zero, size: proxy.size).contains(value.location) {
                                        store.detach(dragging)
                                    }
                                })
                            .contextMenu {
                                if tile.windows.count > 1 {
                                    Button(split == nil ? "并排显示" : "结束并排") { store.toggleSplit(tile.id) }
                                }
                                if customFrame {
                                    Button("放回平铺") { store.fitGroup(tile.id) }
                                }
                                Button(state.zoom == tile.id ? "显示全部" : "聚焦窗口") { store.focus(tile.active, activate: false) }
                                if let item {
                                    Button("恢复浮动") { store.detach(item.id) }
                                    if store.authorized {
                                        Button("不排列「\(item.appName)」") {
                                            var options = store.options
                                            options.excluded.insert(item.bundleID)
                                            store.updateOptions(options)
                                        }
                                    }
                                }
                            }
                            .overlay {
                                if store.authorized, tile.windows.count > 1 {
                                    PreviewHandles(store: store, tile: tile, split: split, bounds: bounds)
                                }
                            }
                            .position(x: rect.midX, y: proxy.size.height - rect.midY)
                    }
                    if let selection {
                        Rectangle().fill(.indigo.opacity(0.3)).overlay { Rectangle().stroke(.white, lineWidth: 1.5) }
                            .frame(width: selection.width, height: selection.height)
                            .position(x: selection.midX, y: proxy.size.height - selection.midY)
                            .allowsHitTesting(false)
                    }
                    if let drop {
                        let rect = drop.frame
                        RoundedRectangle(cornerRadius: 10).fill(.indigo.opacity(0.33))
                            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.white, lineWidth: 2) }
                            .overlay {
                                Image(systemName: drop.edge == .center ? "square.on.square" : "rectangle.split.2x1")
                                    .foregroundStyle(.white).font(.title3).padding(10).background(.indigo, in: Circle())
                            }
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: proxy.size.height - rect.midY)
                            .allowsHitTesting(false)
                    }
                    if !floating.isEmpty {
                        VStack {
                            Spacer()
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 3) {
                                    ForEach(floating) { item in
                                        Button {
                                            store.dock(item.id, edge: .right)
                                        } label: {
                                            AppIcon(app: item.bundleID, size: 34)
                                        }.buttonStyle(.plain).help("添加到右侧 · \(item.label)")
                                            .contextMenu {
                                                Button("添加到左侧") { store.dock(item.id, edge: .left) }
                                                Button("添加到右侧") { store.dock(item.id, edge: .right) }
                                                Button("合并到标签组") {
                                                    let target = store.managed.first(where: { $0 == store.current }) ?? store.managed.first
                                                    store.dock(item.id, edge: .center, target: target)
                                                }
                                            }
                                    }
                                }.padding(.horizontal, 7).padding(.vertical, 4)
                            }
                            .frame(width: min(bounds.width, CGFloat(floating.count) * 37 + 12), height: 42)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                            .padding(.bottom, 12)
                        }
                    }
                }
            }
            .coordinateSpace(name: "board")
            .animation(reduceMotion || store.resizing ? nil : .smooth(duration: 0.24), value: projection.frames)
        }
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(.black.opacity(0.08)) }
    }

    // A moved group can overlap other tiles. Draw and hit-test in the same order.
    private func stacked(_ tiles: [LayoutTile], state: ViewState) -> [LayoutTile] {
        guard let groups = state.groups else { return tiles }
        return tiles.filter { groups[$0.id]?.frame == nil } + tiles.filter { groups[$0.id]?.frame != nil }
    }

    private func hit(_ point: CGPoint, window: String, bounds: CGRect, tiles: [LayoutTile]) -> DropSite? {
        if !bounds.contains(point) && bounds.insetBy(dx: -18, dy: -18).contains(point) {
            let edge = DockEdge.region(at: point, in: bounds)
            return DropSite(window: window, target: nil, edge: edge, frame: edge.preview(in: bounds))
        }
        guard let tile = tiles.last(where: { $0.frame.contains(point) }) else { return nil }
        let edge = DockEdge.region(at: point, in: tile.frame)
        if tile.windows.contains(window) && (tile.windows.count < 2 || edge == .center) { return nil }
        return DropSite(window: window, target: tile.active, edge: edge, frame: edge.preview(in: tile.frame))
    }
}

private struct DividerHit: View {
    let store: MeldStore
    let seam: LayoutSeam
    let height: CGFloat
    @State private var over = false

    var body: some View {
        let r = seam.frame, vertical = seam.vertical
        Capsule().fill(.white.opacity(over ? 1 : 0.6))
            .frame(width: vertical ? 3 : min(22, r.width), height: vertical ? min(22, r.height) : 3)
            .frame(width: r.width, height: r.height)
            .contentShape(Rectangle())
            .onHover { value in
                guard over != value else { return }
                over = value
                if value { (vertical ? NSCursor.resizeLeftRight : .resizeUpDown).push() }
                else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("board"))
                .onChanged { update($0.location, false) }.onEnded { update($0.location, true) })
            .position(x: r.midX, y: height - r.midY)
    }

    func update(_ p: CGPoint, _ finished: Bool) {
        let b = seam.bounds
        let ratio = seam.vertical ? (p.x - b.minX) / b.width : (height - p.y - b.minY) / b.height
        store.resize(seam.id, ratio: ratio, finished: finished)
    }
}

private extension LayoutTile {
    var showsHeader: Bool { frame.width >= 110 && frame.height >= (windows.count > 1 ? 60 : 93) }
}

/// Both the preview and the desktop use the same pair, including the fallback
/// when a tab is minimized. Dragging either side moves that window.
private struct SplitPreview {
    let left: String
    let right: String
    let position: CGFloat

    init?(tile: LayoutTile, state: ViewState) {
        guard let group = state.groups?[tile.id], let ratio = group.split,
              let pair = group.visiblePair(in: tile), pair.count == 2 else { return nil }
        left = pair[0]
        right = pair[1]
        position = tile.frame.width * CGFloat(min(0.85, max(0.15, ratio)))
    }

    func source(at point: CGPoint, in tile: LayoutTile) -> String {
        if tile.showsHeader && point.y < 32 { return tile.active }
        return point.x < position ? left : right
    }
}

/// The grips sit outside the pane's drag gesture, so moving a group never
/// detaches the selected tab. Convert the pointer delta to display points.
private struct PreviewHandles: View {
    let store: MeldStore
    let tile: LayoutTile
    let split: SplitPreview?
    let bounds: CGRect

    private enum Handle { case move, resize, divider }

    var body: some View {
        let width = tile.frame.width, height = tile.frame.height
        ZStack {
            VStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: 2) {
                        Circle().frame(width: 2, height: 2)
                        Circle().frame(width: 2, height: 2)
                    }
                }
            }
            .foregroundStyle(.secondary)
            .frame(width: 20, height: 26)
            .contentShape(Rectangle()).help("拖动窗口组")
            .gesture(drag(.move))
            .position(x: 12, y: 15.5)
            .opacity(tile.showsHeader ? 1 : 0)

            Path { path in
                for offset: CGFloat in [5, 9, 13] {
                    path.move(to: CGPoint(x: offset, y: 16))
                    path.addLine(to: CGPoint(x: 16, y: offset))
                }
            }
            .stroke(.secondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .frame(width: 20, height: 20).contentShape(Rectangle())
            .help("调整窗口组大小").gesture(drag(.resize))
            .position(x: width - 11, y: height - 11)
            .opacity(width > 48 && height > 48 ? 1 : 0)

            if let split {
                let top: CGFloat = tile.showsHeader ? 32 : 0
                Capsule().fill(Color.iris.opacity(0.7))
                    .frame(width: 3, height: min(19, (height - top) / 2))
                    .frame(width: 10, height: max(0, height - top))
                    .contentShape(Rectangle()).help("调整两侧宽度")
                    .gesture(drag(.divider))
                    .position(x: split.position, y: (height + top) / 2)
            }
        }
    }

    private func drag(_ handle: Handle) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("board"))
            .onChanged { update(handle, delta: $0.translation, finished: false) }
            .onEnded { update(handle, delta: $0.translation, finished: true) }
    }

    private func update(_ handle: Handle, delta: CGSize, finished: Bool) {
        let plan = store.groupDrag?.plan ?? store.arrangement.plans[store.selected]
        guard let group = plan?.groups[tile.id] else { return }
        let dx = delta.width * store.canvas.width / max(bounds.width, 1)
        let dy = delta.height * store.canvas.height / max(bounds.height, 1)
        let frame = group.outer
        switch handle {
        case .move:
            store.changeFrame(tile.id, to: frame.offsetBy(dx: dx, dy: -dy), finished: finished)
        case .resize:
            let minimum = store.minimum(for: group)
            let width = max(minimum.width, min(frame.width + dx, store.canvas.maxX - frame.minX))
            let height = max(minimum.height, min(frame.height + dy, frame.maxY - store.canvas.minY))
            let next = CGRect(x: frame.minX, y: frame.maxY - height, width: width, height: height)
            store.changeFrame(tile.id, to: next, finished: finished)
        case .divider:
            guard let divider = group.divider else { return }
            store.slideDivider(tile.id, to: divider.midX + dx, finished: finished)
        }
    }
}

private struct GlassPane: View {
    let store: MeldStore
    let tile: LayoutTile
    let split: SplitPreview?
    let customFrame: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isDesktop = tile.active == ViewState.desktop
        let grouped = tile.windows.count > 1
        let light = scheme == .light
        let tint: Color = light ? .white : Color(red: 0.075, green: 0.069, blue: 0.16)
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        ZStack {
            if isDesktop {
                shape.fill(.white.opacity(0.08))
                    .overlay { shape.strokeBorder(.white.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [5,4])) }
                    .overlay { Label("桌面", systemImage: "display").foregroundStyle(.white) }
                    .onTapGesture(count: 2) { store.focus(tile.active, activate: false) }
                    .help("浮动桌面")
            } else {
                shape.fill(LinearGradient(colors: [tint.opacity(light ? 0.9 : 0.76), tint.opacity(light ? 0.68 : 0.51)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                VStack(spacing: 0) {
                    if tile.showsHeader {
                        header
                            .frame(height: 31)
                            .background(tint.opacity(grouped ? 0.55 : 0.27))
                        Divider().opacity(0.45)
                    }
                    if let split {
                        HStack(spacing: 0) {
                            pane(split.left).frame(width: split.position)
                                .overlay(alignment: .trailing) {
                                    Rectangle().fill(Color.iris.opacity(0.46)).frame(width: 1.5)
                                }
                            pane(split.right)
                        }
                    } else {
                        pane(tile.active)
                    }
                }
                .animation(reduceMotion || store.resizing ? nil : .smooth(duration: 0.18), value: split != nil)
            }
        }
        .clipShape(shape)
        .overlay {
            if !isDesktop {
                shape.strokeBorder(grouped ? Color.iris.opacity(0.75) : .white.opacity(light ? 0.75 : 0.29),
                                   lineWidth: grouped ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
        }
        .shadow(color: .black.opacity(customFrame ? 0.22 : 0.13), radius: customFrame ? 9 : 5, y: 3)
    }

    @ViewBuilder private var header: some View {
        if tile.windows.count > 1 {
            PreviewGroupHeader(store: store, tile: tile, split: split, customFrame: customFrame)
        } else {
            HStack(spacing: 4) {
                ForEach([Color(red: 1, green: 0.39, blue: 0.36), .orange, .green], id: \.self) { color in
                    Circle().fill(color).frame(width: 7, height: 7)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { store.focus(tile.active, activate: false) }
            .onTapGesture { store.select(tile.active) }
        }
    }

    private func pane(_ id: String) -> some View {
        let item = store.window(id)
        return GeometryReader { proxy in
            let width = proxy.size.width, height = proxy.size.height
            let large = width >= 86 && height >= 60
            let icon = min(82, height * (large ? 0.6 : 0.76), width * 0.6)
            ZStack {
                if let thumbnail = store.previews.images[id], large {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable().aspectRatio(contentMode: .fit).padding(4)
                } else if let item {
                    VStack(spacing: 2) {
                        AppIcon(app: item.bundleID, size: icon)
                            .shadow(color: .black.opacity(0.10), radius: 4, y: 3)
                        if large {
                            Text(item.appName).lineLimit(1).font(.system(size: icon > 56 ? 14 : 12, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.86))
                        }
                    }
                }
            }
            .frame(width: width, height: height)
            .background(Color.iris.opacity(split != nil && tile.active == id ? 0.07 : 0))
            .clipped()
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { store.focus(id, activate: false) }
        .onTapGesture { store.select(id) }
        .help(item?.label ?? "")
    }
}

private struct PreviewGroupHeader: View {
    let store: MeldStore
    let tile: LayoutTile
    let split: SplitPreview?
    let customFrame: Bool

    var body: some View {
        HStack(spacing: 4) {
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(tile.windows, id: \.self) { id in
                            if let app = store.window(id) { tab(app).id(id) }
                        }
                    }
                }
                .onChange(of: tile.active, initial: true) { _, id in reader.scrollTo(id, anchor: .center) }
            }
            Divider().frame(height: 15)
            Button { store.toggleSplit(tile.id) } label: {
                HStack(spacing: 3) {
                    Image(systemName: split == nil ? "rectangle.split.2x1" : "square.on.square")
                    if tile.frame.width >= 260 { Text(split == nil ? "并排" : "标签") }
                }
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 5).frame(height: 23).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.iris)
            .help(split == nil ? "并排显示" : "结束并排")
            .accessibilityLabel(split == nil ? "并排显示" : "结束并排")
            if customFrame {
                IconButton(name: "square.grid.2x2", help: "放回平铺", size: 22) {
                    store.fitGroup(tile.id)
                }
            }
        }
        .padding(.horizontal, 5)
        .padding(.leading, store.authorized ? 17 : 0)
    }

    private func tab(_ app: ManagedWindow) -> some View {
        let selected = app.id == tile.active
        let paired = app.id == split?.left || app.id == split?.right
        let sameApp = tile.windows.contains { $0 != app.id && store.window($0)?.bundleID == app.bundleID }
        return Button { store.select(app.id) } label: {
            HStack(spacing: 4) {
                AppIcon(app: app.bundleID, size: 15)
                if tile.frame.width >= 155 {
                    Text(sameApp && !app.title.isEmpty ? app.title : app.appName)
                        .lineLimit(1).truncationMode(.middle)
                        .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                        .frame(maxWidth: 104)
                }
            }
            .padding(.horizontal, 7).frame(height: 22)
            .background(Color.iris.opacity(selected ? 0.18 : paired ? 0.09 : 0),
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: app.id == split?.left ? .leading : .trailing) {
                if paired { Capsule().fill(Color.iris).frame(width: 2, height: 10).padding(.horizontal, 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(app.label).accessibilityLabel(app.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu { Button("移出标签组") { store.detach(app.id) } }
    }
}
