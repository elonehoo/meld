import AppKit
import SwiftUI

extension MeldStore {
    func option<T>(_ key: WritableKeyPath<Options, T>) -> Binding<T> {
        Binding { self.options[keyPath: key] } set: { value in
            var new = self.options
            new[keyPath: key] = value
            self.updateOptions(new)
        }
    }
}

private struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 14, weight: .semibold))
            VStack(alignment: .leading, spacing: 12) {
                content
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13))
            .toggleStyle(.switch)
        }
    }
}

struct PreferencesPage: View {
    let store: MeldStore
    @Environment(SoftwareUpdates.self) private var updates: SoftwareUpdates?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !store.authorized { PermissionRow() }
                SettingsGroup(title: "窗口组") {
                    Toggle("重新打开 Meld 时恢复上次的窗口组", isOn: store.option(\.restore))
                    Text("退出时始终将窗口放回原位。窗口组记录只保留在本机。")
                        .font(.callout).foregroundStyle(.secondary)
                    Divider()
                    Toggle("调度中心只显示每组的当前标签", isOn: store.option(\.singleWindowInMissionControl))
                    Text("切换时隐藏后台 App，不把窗口最小化到 Dock。分栏时保留两个窗口。如果 App 还有其他独立窗口，调度中心可能显示多个窗口。")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Divider()
                    Toggle("在窗口面板预览窗口内容", isOn: Binding(get: { store.options.previews },
                                                             set: { store.setPreviews($0) }))
                        .disabled(!store.authorized)
                    Text("可选，需要屏幕录制权限。只在查看面板时读取已合并窗口的静态图像，不保存或上传。")
                        .font(.callout).foregroundStyle(.secondary)
                    Divider()
                    Toggle("拖动窗口组时显示窗口内容", isOn: Binding(get: { store.options.pictures == true },
                                                             set: { store.setPictures($0) }))
                        .disabled(!store.authorized)
                    Text("可选，需要屏幕录制权限。只在按下外框或开始拖动时读取一次静态图像，松手后清除，不保存或上传。读取时系统会短暂显示录制标记。关闭时用应用图标代替。")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SettingsGroup(title: "拖放与手势") {
                    Toggle("拖动窗口并悬停在另一窗口上时合并", isOn: store.option(\.dragMerge))
                    Divider()
                    Toggle("仅在按住 ⌥ 时触发拖放合并", isOn: store.option(\.requireOption)).disabled(!store.options.dragMerge)
                    Divider()
                    Toggle("按住 ⌥ 并在触控板上捏合以缩放窗口组", isOn: store.option(\.gestures))
                }
                SettingsGroup(title: "排除的应用") {
                    HStack {
                        Text("Meld 不会合并以下应用的窗口。").foregroundStyle(.secondary)
                        Spacer()
                        Button("添加应用…", action: addApp)
                    }
                    ForEach(store.options.excluded.sorted(), id: \.self) { bundle in
                        HStack(spacing: 8) {
                            AppIcon(app: bundle, size: 24)
                            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
                            Text(url?.deletingPathExtension().lastPathComponent ?? bundle).lineLimit(1)
                            Spacer()
                            IconButton(name: "minus.circle", help: "允许合并") {
                                var options = store.options
                                options.excluded.remove(bundle)
                                store.updateOptions(options)
                            }
                        }
                    }
                }
                if let updates {
                    SettingsGroup(title: "软件更新") {
                        HStack {
                            Toggle("自动检查更新", isOn: Binding(get: { updates.automaticallyChecks },
                                                            set: updates.setAutomaticChecks))
                            Spacer()
                            Button(updates.actionTitle, action: updates.check).disabled(!updates.canCheck)
                        }
                        Text("从 GitHub Releases 检查新版。确认后才会下载、安装并重新打开 Meld。")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack {
                    Text("Meld " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")).foregroundStyle(.secondary)
                    if updates == nil {
                        Text("此构建已停用软件更新").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("退出 Meld") { NSApp.terminate(nil) }
                }
            }.padding(.bottom, 2)
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            var options = store.options
            options.excluded.formUnion(panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier })
            store.updateOptions(options)
        }
    }
}

struct Guide: View {
    let store: MeldStore
    var body: some View {
        VStack(alignment: .leading, spacing: 21) {
            Text("使用 Meld").font(.title2.bold())
            row("square.on.square", "合并窗口", "点击「合并窗口」勾选两个或更多窗口，或拖动窗口悬停在另一个窗口上约 0.4 秒松开，即可放入同一个外框。")
            row("rectangle.split.2x1", "组内并排显示", "点击外框右上角的分栏按钮，让组内两个 App 并排显示。拖动中间的分隔线可调整两侧宽度，缩放整组时会保留比例。")
            row("arrow.up.left.and.arrow.down.right", "移动与缩放", "拖动顶部手柄或空白处移动整组，拖动四边或四角调整大小，双击顶部放大或还原。按住 ⌥ 在组内捏合可连续缩放。")
            row("arrow.left.arrow.right", "标签排序与移出", "点击标签切换 App，左右拖动标签调整顺序，将标签拖出标签栏或右键即可移出。按住 ⌥ 拖动组内窗口的标题栏可将其拖入其他窗口组。")
            row("menubar.rectangle", "菜单栏常驻", "关闭面板后，点击顶部菜单栏图标可随时合并或解散窗口组。退出 Meld 会自动恢复所有窗口原位。")
            HStack {
                Spacer()
                Button("知道了") { store.showingGuide = false }.buttonStyle(CapsuleAction(primary: true))
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(28).frame(width: 460)
    }

    func row(_ icon: String, _ title: String, _ subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(Color.iris).frame(width: 24)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
