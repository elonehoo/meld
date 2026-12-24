import SwiftUI
import MeldCore

struct ControlCenter: View {
    @Bindable var store: MeldStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 0) {
            MenuRail(store: store)
                .frame(width: 183)
                .background(MaterialSidebar())
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Text(store.page.rawValue).font(.system(size: 22, weight: .semibold))
                    if store.page == .layout || store.page == .saved {
                        displayPicker
                    }
                    Spacer()
                    if store.page == .layout {
                        HistoryButtons(store: store)
                        Button {
                            showSave.toggle()
                        } label: {
                            Label("保存视图", systemImage: "bookmark")
                        }
                        .buttonStyle(CapsuleAction()).disabled(store.managed.isEmpty)
                        .popover(isPresented: $showSave) { SaveMenu(store: store, showing: $showSave) }
                        Button {
                            store.showingMerge = true
                        } label: {
                            Label("合并窗口", systemImage: "square.on.square")
                        }.buttonStyle(CapsuleAction(primary: true))
                    }
                }
                .frame(height: 76)
                Group {
                    switch store.page {
                    case .layout: LayoutPage(store: store)
                    case .saved: SavedPage(store: store)
                    case .keys: KeysPage(store: store)
                    case .preferences: PreferencesPage(store: store)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.horizontal, 27).padding(.bottom, 23)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .ignoresSafeArea()
        .frame(minWidth: 865, minHeight: 622)
        .tint(.iris)
        .sheet(isPresented: $store.showingGuide) { Guide(store: store) }
        .sheet(isPresented: $store.showingMerge, onDismiss: {
            guard let first = mergedWindow else { return }
            mergedWindow = nil
            store.dismissControl()
            store.select(first, activate: true)
            store.refresh()
        }) {
            MergeSheet(store: store, mergedWindow: $mergedWindow)
        }
        .overlay(alignment: .top) {
            if let message = store.notice {
                Text(message).font(.body.weight(.medium)).padding(.vertical, 10).padding(.horizontal, 18)
                    .background(.regularMaterial, in: Capsule()).shadow(color: .black.opacity(0.18), radius: 8, y: 4)
                    .padding(.top, 72).allowsHitTesting(false)
            }
        }
    }

    @State private var showSave = false
    @State private var mergedWindow: String?
    @ViewBuilder private var displayPicker: some View {
        if !store.authorized {
            Text("仅演示").font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.iris)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color.iris.opacity(0.1), in: Capsule())
        } else {
            Menu {
                ForEach(store.displays) { d in
                    Button {
                        store.selected = d.id
                    } label: { Text(d.name) }
                }
            } label: {
                Label(store.screen.name, systemImage: "display").lineLimit(1).foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton).frame(maxWidth: 155, alignment: .leading)
        }
    }
}

private struct MenuRail: View {
    let store: MeldStore
    @State private var hover: Page?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                Text("Meld").font(.system(size: 23, weight: .bold, design: .rounded))
            }
            .padding(.leading, 5).padding(.top, 46).padding(.bottom, 23)
            ForEach(Page.allCases) { page in
                Button {
                    store.page = page
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: page.symbol).font(.system(size: 15, weight: .medium)).frame(width: 20)
                        Text(page.rawValue).font(.system(size: 14, weight: page == store.page ? .semibold : .regular))
                        Spacer()
                    }
                    .foregroundStyle(page == store.page ? Color.iris : Color.primary.opacity(0.85))
                    .padding(.horizontal, 13).frame(height: 38)
                    .contentShape(Rectangle())
                    .background {
                        RoundedRectangle(cornerRadius: 10).fill(page == store.page ? Color.iris.opacity(0.13) :
                                                                    Color.primary.opacity(hover == page ? 0.055 : 0))
                    }
                }
                .buttonStyle(.plain)
                .onHover { entered in hover = entered ? page : (hover == page ? nil : hover) }
                .accessibilityAddTraits(page == store.page ? .isSelected : [])
            }
            Spacer()
            Button { store.showingGuide = true } label: {
                Label("使用指南", systemImage: "questionmark.circle").frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, 13).padding(.vertical, 9)
            Divider().padding(.horizontal, 7)
            HStack(spacing: 7) {
                Circle().fill(store.authorized ? Color.green : .orange).frame(width: 7, height: 7)
                Text(store.authorized ? "已连接桌面" : "等待授权").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("关于 Meld") { NSApp.orderFrontStandardAboutPanel(nil) }
                    Button("退出 Meld") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 20, height: 20)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多选项")
            }.padding(.leading, 15).padding(.trailing, 11).padding(.top, 8).padding(.bottom, 17)
        }
        .padding(.horizontal, 12)
    }
}

private struct HistoryButtons: View {
    let store: MeldStore
    var body: some View {
        HStack(spacing: 1) {
            IconButton(name: "chevron.left", help: "后退") { store.perform(.back) }.disabled(!store.space.canGoBack)
            IconButton(name: "chevron.right", help: "前进") { store.perform(.forward) }.disabled(!store.space.canGoForward)
        }
        .foregroundStyle(.secondary)
    }
}

private struct LayoutPage: View {
    let store: MeldStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DesktopView(store: store)
            HStack(spacing: 6) {
                Image(systemName: store.limits.isEmpty ? "cursorarrow.motionlines" : "exclamationmark.triangle")
                Text(store.limits.isEmpty ? "拖动外框调整大小，双击顶部放大或还原" : "部分 App 有最小尺寸，请放大外框或切回标签")
                    .lineLimit(1)
                Spacer()
                if store.state.zoom != nil || store.state.selection != nil {
                    Button("显示全部") { store.perform(.everything) }.foregroundStyle(Color.iris)
                } else if !store.authorized {
                    Button {
                        store.desktop.space.change { $0 = Desktop.example.space.state }
                        store.focused = store.visibleIDs.first
                    } label: { Label("重置演示", systemImage: "arrow.counterclockwise") }
                } else {
                    Button("全部浮动") { store.perform(.floatAll) }.disabled(store.managed.isEmpty)
                }
            }
            .foregroundStyle(.secondary).font(.system(size: 12)).buttonStyle(.plain).padding(.top, 11)
            HStack {
                Text(store.authorized ? "快速布局" : "试用布局").font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(store.authorized ? "\(store.items.count) 个窗口" : "仅影响上方示例，不会移动桌面窗口")
                    .foregroundStyle(.secondary).font(.system(size: 12))
            }
            .padding(.bottom, 12).padding(.top, 23)
            HStack(spacing: 10) {
                ForEach(Preset.allCases, id: \.self) { preset in
                    PresetButton(preset: preset, selected: store.state.preset == preset) {
                        if preset == .tabs { store.showingMerge = true }
                        else { store.arrange(preset) }
                    }.disabled(store.items.isEmpty && preset != .tabs)
                    .help(preset == .tabs ? "选择要合并的窗口" :
                            (store.authorized ? "排列当前显示器的所有可用窗口" : "试用演示窗口布局"))
                }
            }
            if !store.authorized {
                PermissionRow().padding(.top, 21)
            } else {
                HStack(spacing: 12) {
                    Text("窗口").fontWeight(.medium)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(store.items) { item in
                                let arranged = store.managed.contains(item.id)
                                Button {
                                    if arranged { store.detach(item.id) } else { store.dock(item.id, edge: .right) }
                                } label: {
                                    HStack(spacing: 4) {
                                        AppIcon(app: item.bundleID, size: 22)
                                        Text(item.appName).lineLimit(1)
                                        Image(systemName: arranged ? "minus" : "plus").font(.caption)
                                    }
                                    .padding(.horizontal, 9).padding(.vertical, 4)
                                    .background(.primary.opacity(0.055), in: Capsule())
                                }.buttonStyle(.plain).help((arranged ? "移出布局 · " : "加入布局 · ") + item.label)
                            }
                        }
                    }.frame(height: 40)
                    IconButton(name: "arrow.clockwise", help: "刷新窗口并重新应用布局") {
                        store.refresh()
                        store.commit(force: true)
                    }
                }.padding(.top, 14)
            }
        }
    }
}

struct PermissionRow: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "accessibility").font(.system(size: 25, weight: .medium)).foregroundStyle(Color.iris)
            VStack(alignment: .leading, spacing: 4) {
                Text("当前版本尚未获得窗口控制权限").font(.system(size: 14, weight: .semibold))
                Text("开关已打开仍无效？请移除旧的 Meld 并重新添加当前版本。").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            Button { WindowAccess.requestPermission() } label: {
                HStack(spacing: 5) { Text("打开系统设置"); Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)) }
            }.buttonStyle(CapsuleAction(primary: true))
        }.padding(.horizontal, 16).frame(height: 68)
            .background(Color.iris.opacity(0.075), in: RoundedRectangle(cornerRadius: 13))
    }
}

private struct SaveMenu: View {
    let store: MeldStore
    @Binding var showing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("保存当前视图").font(.headline)
            ForEach(1...9, id: \.self) { n in
                let saved = store.space.views[n]
                Button {
                    store.save(n)
                    showing = false
                } label: {
                    HStack {
                        Text("\(n)").font(.body.monospacedDigit().weight(.medium)).frame(width: 22, height: 21)
                            .background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 5))
                        Text(saved?.name ?? "未使用").lineLimit(1)
                        Spacer()
                        Text(saved == nil ? "保存" : "覆盖").font(.caption).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.padding(16).frame(width: 220)
    }
}
