import SwiftUI
import MeldCore

private struct DropTarget: Equatable {
    let window: String
    let target: String
    let frame: CGRect
}

struct DesktopView: View {
    let store: MeldStore
    @State private var drop: DropTarget?
    @State private var dragging: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let managed = Set(store.managed)
        let floating = store.items.filter { !managed.contains($0.id) }
        let empty = managed.isEmpty
        let reserved = !floating.isEmpty && !empty ? 48.0 : 0
        GeometryReader { proxy in
            let bounds = CGRect(x: 18, y: 18 + reserved, width: max(0, proxy.size.width - 36),
                                height: max(0, proxy.size.height - 36 - reserved))
            let projected = stacked(store.state.project(in: bounds, visible: Set(store.visibleIDs)))
            ZStack {
                Dusk()
                if projected.isEmpty {
                    VStack(spacing: 13) {
                        HStack(spacing: -7) {
                            ForEach(floating.prefix(7)) { item in
                                AppIcon(app: item.bundleID, size: 53).shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                            }
                        }
                        Text(floating.isEmpty ? "当前没有可合并的窗口" : "\(floating.count) 个窗口等待合并")
                            .font(.headline).foregroundStyle(.white)
                        if floating.count >= 2 {
                            Button("合并窗口") {
                                store.mergeSeed = nil
                                store.showingMerge = true
                            }.buttonStyle(CapsuleAction())
                        }
                    }
                } else {
                    ForEach(projected) { item in
                        let rect = item.frame
                        let activeWindow = store.window(item.active)
                        let split = SplitPreview(group: item)
                        GlassPane(store: store, group: item, split: split)
                            .frame(width: rect.width, height: rect.height)
                            .opacity(dragging.map(item.windows.contains) == true ? 0.45 : 1)
                            .contentShape(Rectangle())
                            .simultaneousGesture(DragGesture(minimumDistance: 6, coordinateSpace: .named("board"))
                                .onChanged { value in
                                    let origin = CGPoint(x: value.startLocation.x - rect.minX,
                                                         y: value.startLocation.y - (proxy.size.height - rect.maxY))
                                    let source = dragging ?? split?.source(at: origin, in: item) ?? item.active
                                    dragging = source
                                    let point = CGPoint(x: value.location.x, y: proxy.size.height - value.location.y)
                                    drop = hit(point, window: source, groups: projected)
                                }
                                .onEnded { value in
                                    defer { dragging = nil; drop = nil }
                                    if let drop {
                                        store.attachWindow(drop.window, to: drop.target)
                                    } else if let dragging, !CGRect(origin: .zero, size: proxy.size).contains(value.location) {
                                        store.detach(dragging)
                                    }
                                })
                            .contextMenu {
                                if item.windows.count > 1 {
                                    Button(split == nil ? "并排显示" : "结束并排") { store.toggleSplit(item.id) }
                                }
                                Button(item.zoomed ? "还原窗口组" : "放大窗口组") { store.toggleZoom(item.id, activate: false) }
                                Button("解散窗口组") { store.dissolveGroup(item.id) }
                                Divider()
                                if let activeWindow {
                                    Button("移出「\(activeWindow.appName)」") { store.detach(activeWindow.id) }
                                    if store.authorized {
                                        Button("不合并「\(activeWindow.appName)」") {
                                            var options = store.options
                                            options.excluded.insert(activeWindow.bundleID)
                                            store.updateOptions(options)
                                        }
                                    }
                                }
                            }
                            .overlay {
                                if store.authorized {
                                    PreviewHandles(store: store, group: item, split: split, bounds: bounds)
                                }
                            }
                            .position(x: rect.midX, y: proxy.size.height - rect.midY)
                    }
                    if let drop {
                        let rect = drop.frame
                        RoundedRectangle(cornerRadius: 10).fill(.indigo.opacity(0.33))
                            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.white, lineWidth: 2) }
                            .overlay {
                                Image(systemName: "square.on.square")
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
                                            if let target = store.activeGroupTarget {
                                                store.attachWindow(item.id, to: target)
                                            }
                                        } label: {
                                            AppIcon(app: item.bundleID, size: 34)
                                        }.buttonStyle(.plain).help("加入当前窗口组 · \(item.label)")
                                            .contextMenu {
                                                ForEach(projected) { group in
                                                    let name = group.windows.compactMap { store.window($0)?.appName }.prefix(2).joined(separator: " + ")
                                                    Button("加入「\(name)」") {
                                                        store.attachWindow(item.id, to: group.active)
                                                    }
                                                }
                                                Divider()
                                                Button("合并窗口…") { store.openMerge(preselecting: item.id) }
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
            .animation(reduceMotion || store.resizing ? nil : .smooth(duration: 0.24), value: projected.map(\.frame))
        }
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(.black.opacity(0.08)) }
    }

    private func stacked(_ items: [ProjectedGroup]) -> [ProjectedGroup] {
        let front = items.filter { $0.zoomed || $0.windows.contains(store.focused ?? "") }
        let back = items.filter { !$0.zoomed && !$0.windows.contains(store.focused ?? "") }
        return back + front
    }

    private func hit(_ point: CGPoint, window: String, groups: [ProjectedGroup]) -> DropTarget? {
        guard let group = groups.last(where: { $0.frame.contains(point) }),
              !group.windows.contains(window) else { return nil }
        return DropTarget(window: window, target: group.active, frame: group.frame)
    }
}

private extension ProjectedGroup {
    var showsHeader: Bool { frame.width >= 110 && frame.height >= 60 }
}

/// Both the preview and the desktop use the same pair, including the fallback
/// when a tab is minimized. Dragging either side moves that window.
private struct SplitPreview {
    let left: String
    let right: String
    let position: CGFloat

    init?(group: ProjectedGroup) {
        guard let pair = group.pair, pair.count == 2, let ratio = group.split else { return nil }
        left = pair[0]
        right = pair[1]
        position = group.frame.width * CGFloat(min(0.85, max(0.15, ratio)))
    }

    func source(at point: CGPoint, in group: ProjectedGroup) -> String {
        if group.showsHeader && point.y < 32 { return group.active }
        return point.x < position ? left : right
    }
}

/// The grips sit outside the pane's drag gesture, so moving a group never
/// detaches the selected tab. Convert the pointer delta to display points.
private struct PreviewHandles: View {
    let store: MeldStore
    let group: ProjectedGroup
    let split: SplitPreview?
    let bounds: CGRect

    private enum Handle { case move, resize, divider }

    var body: some View {
        let width = group.frame.width, height = group.frame.height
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
            .opacity(group.showsHeader ? 1 : 0)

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
                let top: CGFloat = group.showsHeader ? 32 : 0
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
        guard let target = plan?.groups[group.id] else { return }
        let dx = delta.width * store.canvas.width / max(bounds.width, 1)
        let dy = delta.height * store.canvas.height / max(bounds.height, 1)
        let frame = target.outer
        switch handle {
        case .move:
            store.changeFrame(group.id, to: frame.offsetBy(dx: dx, dy: -dy), finished: finished)
        case .resize:
            let minimum = store.minimum(for: target)
            let width = max(minimum.width, min(frame.width + dx, store.canvas.maxX - frame.minX))
            let height = max(minimum.height, min(frame.height + dy, frame.maxY - store.canvas.minY))
            let next = CGRect(x: frame.minX, y: frame.maxY - height, width: width, height: height)
            store.changeFrame(group.id, to: next, finished: finished)
        case .divider:
            guard let divider = target.divider else { return }
            store.slideDivider(group.id, to: divider.midX + dx, finished: finished)
        }
    }
}

private struct GlassPane: View {
    let store: MeldStore
    let group: ProjectedGroup
    let split: SplitPreview?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let light = scheme == .light
        let tint: Color = light ? .white : Color(red: 0.075, green: 0.069, blue: 0.16)
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [tint.opacity(light ? 0.9 : 0.76), tint.opacity(light ? 0.68 : 0.51)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            VStack(spacing: 0) {
                if group.showsHeader {
                    PreviewGroupHeader(store: store, group: group, split: split)
                        .frame(height: 31)
                        .background(tint.opacity(0.55))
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
                    pane(group.active)
                }
            }
            .animation(reduceMotion || store.resizing ? nil : .smooth(duration: 0.18), value: split != nil)
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color.iris.opacity(0.75), lineWidth: 1.5)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.22), radius: 9, y: 3)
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
            .background(Color.iris.opacity(split != nil && group.active == id ? 0.07 : 0))
            .clipped()
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { store.toggleZoom(group.id, activate: false) }
        .onTapGesture { store.select(id) }
        .help(item?.label ?? "")
    }
}

private struct PreviewGroupHeader: View {
    let store: MeldStore
    let group: ProjectedGroup
    let split: SplitPreview?

    var body: some View {
        HStack(spacing: 4) {
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(group.windows, id: \.self) { id in
                            if let app = store.window(id) { tab(app).id(id) }
                        }
                    }
                }
                .onChange(of: group.active, initial: true) { _, id in reader.scrollTo(id, anchor: .center) }
            }
            Divider().frame(height: 15)
            Button { store.toggleSplit(group.id) } label: {
                HStack(spacing: 3) {
                    Image(systemName: split == nil ? "rectangle.split.2x1" : "square.on.square")
                    if group.frame.width >= 260 { Text(split == nil ? "并排" : "标签") }
                }
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 5).frame(height: 23).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.iris)
            .help(split == nil ? "并排显示" : "结束并排")
            .accessibilityLabel(split == nil ? "并排显示" : "结束并排")
            IconButton(name: "xmark", help: "解散窗口组", size: 22) {
                store.dissolveGroup(group.id)
            }
        }
        .padding(.horizontal, 5)
        .padding(.leading, store.authorized ? 17 : 0)
    }

    private func tab(_ app: ManagedWindow) -> some View {
        let selected = app.id == group.active
        let paired = app.id == split?.left || app.id == split?.right
        let sameApp = group.windows.contains { $0 != app.id && store.window($0)?.bundleID == app.bundleID }
        return Button { store.select(app.id) } label: {
            HStack(spacing: 4) {
                AppIcon(app: app.bundleID, size: 15)
                if group.frame.width >= 155 {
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
        .contextMenu { Button("移出窗口组") { store.detach(app.id) } }
    }
}
