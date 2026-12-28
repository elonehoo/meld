import SwiftUI
import MeldCore

struct ControlCenter: View {
    @Bindable var store: MeldStore

    var body: some View {
        HStack(spacing: 0) {
            MenuRail(store: store)
                .frame(width: 183)
                .background(MaterialSidebar())
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Text(store.page.rawValue).font(.system(size: 22, weight: .semibold))
                    if store.page == .groups {
                        displayPicker
                    }
                    Spacer()
                    if store.page == .groups {
                        Button {
                            store.mergeSeed = nil
                            store.showingMerge = true
                        } label: {
                            Label("合并窗口", systemImage: "square.on.square")
                        }.buttonStyle(CapsuleAction(primary: true))
                    }
                }
                .frame(height: 76)
                Group {
                    switch store.page {
                    case .groups: GroupsPage(store: store)
                    case .preferences: PreferencesPage(store: store)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.horizontal, 27).padding(.bottom, 23)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .ignoresSafeArea()
        .frame(minWidth: 820, minHeight: 560)
        .tint(.iris)
        .sheet(isPresented: $store.showingGuide) { Guide(store: store) }
        .sheet(isPresented: $store.showingMerge, onDismiss: {
            store.mergeSeed = nil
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
    @Environment(SoftwareUpdates.self) private var updates: SoftwareUpdates?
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
            if let updates, updates.availableVersion != nil {
                Button(action: updates.check) {
                    Label("有可用更新", systemImage: "arrow.down.circle")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(Color.iris)
                .padding(.horizontal, 13).padding(.vertical, 9)
                .disabled(!updates.canCheck)
                .help(updates.actionTitle)
            }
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
                    if let updates {
                        Button(updates.actionTitle, action: updates.check).disabled(!updates.canCheck)
                    }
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

private struct GroupsPage: View {
    let store: MeldStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DesktopView(store: store)
            HStack(spacing: 6) {
                Image(systemName: store.limits.isEmpty ? "cursorarrow.motionlines" : "exclamationmark.triangle")
                Text(store.limits.isEmpty ? "拖动外框移动或调整大小，右上角可切换并排显示，拖动窗口悬停在另一窗口上即可合并" :
                        "部分 App 有最小尺寸，请放大外框或切回标签")
                    .lineLimit(1)
                Spacer()
                if !store.authorized {
                    Button {
                        store.desktop.state = Desktop.example.state
                        store.focused = store.visibleIDs.first
                    } label: { Label("重置演示", systemImage: "arrow.counterclockwise") }
                } else {
                    Button("解散全部") { store.dissolveAll() }.disabled(store.visibleGroups.isEmpty)
                }
            }
            .foregroundStyle(.secondary).font(.system(size: 12)).buttonStyle(.plain).padding(.top, 11)
            if !store.authorized {
                PermissionRow().padding(.top, 18)
            } else {
                HStack(spacing: 12) {
                    Text("窗口").fontWeight(.medium)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            let managed = Set(store.managed)
                            ForEach(store.items) { item in
                                let grouped = managed.contains(item.id)
                                Button {
                                    if grouped {
                                        store.detach(item.id)
                                    } else if let target = store.activeGroupTarget {
                                        store.attachWindow(item.id, to: target)
                                    } else {
                                        store.openMerge(preselecting: item.id)
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        AppIcon(app: item.bundleID, size: 22)
                                        Text(item.appName).lineLimit(1)
                                        Image(systemName: grouped ? "minus" : "plus").font(.caption)
                                    }
                                    .padding(.horizontal, 9).padding(.vertical, 4)
                                    .background(grouped ? Color.iris.opacity(0.11) : .primary.opacity(0.055), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .help((grouped ? "移出窗口组 · " : (store.activeGroupTarget != nil ? "加入当前窗口组 · " : "选择窗口合并 · ")) + item.label)
                            }
                        }
                    }.frame(height: 40)
                    IconButton(name: "arrow.clockwise", help: "刷新窗口列表") {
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
