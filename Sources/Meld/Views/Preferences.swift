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
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !store.authorized { PermissionRow() }
                SettingsGroup(title: "窗口") {
                    HStack {
                        Text("窗口间距")
                        Spacer()
                        Slider(value: store.option(\.gap), in: 6...30, step: 1).frame(width: 195)
                        Text("\(Int(store.options.gap)) pt").monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                    Divider()
                    Toggle("重新打开 Meld 时恢复上次布局", isOn: store.option(\.restore))
                    Text("退出时始终将窗口放回原位。布局和已存视图只保留在本机。")
                        .font(.callout).foregroundStyle(.secondary)
                    Divider()
                    Toggle("在布局面板预览窗口内容", isOn: Binding(get: { store.options.previews },
                                                             set: { store.setPreviews($0) }))
                        .disabled(!store.authorized)
                    Text("可选，需要屏幕录制权限。只在查看布局时读取已排列窗口的静态图像，不保存或上传。")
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
                    Toggle("拖动窗口到屏幕或其他窗口边缘时停靠", isOn: store.option(\.docking))
                    Divider()
                    Toggle("仅在按住 ⌥ 时停靠", isOn: store.option(\.requireOption)).disabled(!store.options.docking)
                    Divider()
                    Toggle("按住 ⌥ 并在触控板上捏合以缩放布局", isOn: store.option(\.gestures))
                    Divider()
                    Toggle("双击已停靠窗口的标题栏聚焦", isOn: store.option(\.doubleClick))
                    Divider()
                    Toggle("按住 ⌘ ⇧ 拖动，框选并放大多个窗口", isOn: store.option(\.frameDrag))
                }
                SettingsGroup(title: "排除的应用") {
                    HStack {
                        Text("Meld 不会排列以下应用的窗口。").foregroundStyle(.secondary)
                        Spacer()
                        Button("添加应用…", action: addApp)
                    }
                    ForEach(store.options.excluded.sorted(), id: \.self) { bundle in
                        HStack(spacing: 8) {
                            AppIcon(app: bundle, size: 24)
                            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
                            Text(url?.deletingPathExtension().lastPathComponent ?? bundle).lineLimit(1)
                            Spacer()
                            IconButton(name: "minus.circle", help: "允许排列") {
                                var options = store.options
                                options.excluded.remove(bundle)
                                store.updateOptions(options)
                            }
                        }
                    }
                }
                HStack {
                    Text("Meld " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")).foregroundStyle(.secondary)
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

struct KeysPage: View {
    let store: MeldStore
    private let rows = [
        ("打开 Meld", "M", "open"), ("排列所有窗口", "A", "arrange"), ("恢复当前窗口浮动", "F", "float"),
        ("显示全部", "Space", "everything"), ("聚焦或取消聚焦", "↩", "frame-window"),
        ("退出一层", "↑", "zoom-out"), ("进入一层", "↓", "zoom-in"),
        ("左 / 右相邻窗口", "← / →", "neighbour?dir=left"), ("上 / 下相邻窗口", "⇧ ↑ / ↓", "neighbour?dir=up"),
        ("后退 / 前进", "[ / ]", "back"), ("下一个标签", "T", "next-tab"), ("上一个标签", "⇧ T", "previous-tab"),
        ("显示或隐藏桌面区域", "D", "toggle-desktop"), ("在一旁打开访达", "N", "split-finder"),
        ("保存视图", "⇧ 1–9", "save-view?n=1"), ("打开视图", "1–9", "view?n=1")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                SettingsGroup(title: "全局快捷键") {
                    Toggle("启用快捷键", isOn: store.option(\.keys))
                    Divider()
                    Picker("组合键", selection: store.option(\.alternate)) {
                        Text("⌃ ⌥").tag(false)
                        Text("⌃ ⌥ ⌘").tag(true)
                    }.pickerStyle(.segmented).frame(width: 270)
                    if !store.authorized {
                        Text("开启辅助功能后生效，演示期间不会占用快捷键。").font(.callout).foregroundStyle(.secondary)
                    } else if !store.conflicts.isEmpty {
                        Text("以下按键不可用，可切换组合键重试。  " + store.conflicts.joined(separator: "、"))
                            .font(.callout).foregroundStyle(.orange)
                    }
                    if store.overviewKey == "0" {
                        Text("\(store.options.prefix)Space 已被占用，使用 \(store.options.prefix)0 显示全部。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                SettingsGroup(title: "操作与命令") {
                    Text("点击右侧图标，复制对应的 meld:// 链接。").font(.callout).foregroundStyle(.secondary)
                    ForEach(rows.indices, id: \.self) { index in
                        let row = rows[index]
                        Divider()
                        HStack {
                            Text(row.0)
                            Spacer()
                            Text(store.options.prefix + " " + (row.2 == "everything" ? store.overviewKey : row.1))
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .padding(.horizontal, 8).frame(height: 24)
                                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                            IconButton(name: "link", help: "复制 meld://" + row.2, size: 24) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString("meld://" + row.2, forType: .string)
                                store.toast("已复制链接")
                            }
                        }
                    }
                }
            }
        }
    }
}

struct Guide: View {
    let store: MeldStore
    var body: some View {
        VStack(alignment: .leading, spacing: 21) {
            Text("使用 Meld").font(.title2.bold())
            row("rectangle.split.2x1", "分屏与停靠", "拖动窗口标题栏到屏幕边缘或另一个窗口的边缘，看到高亮后松开。拖动中间的分隔线可以改变两侧大小。")
            row("square.on.square", "合并窗口", "选中至少两个窗口。拖顶部空白处移动整组，拖边角调整大小。右上角可添加窗口或并排查看，拖出一个标签可让它单独浮动。")
            row("arrow.up.left.and.arrow.down.right", "聚焦与返回", "双击预览或已停靠窗口的标题栏空白处聚焦。按住 ⌘ ⇧ 框住多个窗口的中心，可同时放大。用 \(store.options.prefix)\(store.overviewKey) 显示全部。")
            row("bookmark", "保存布局", "用 \(store.options.prefix)⇧ 加数字 1–9 保存视图。用 \(store.options.prefix) 加相同数字切换。")
            row("menubar.rectangle", "菜单栏常驻", "关闭面板后，点击屏幕顶部的分栏图标可重新打开。选择「全部浮动」或退出 Meld 可以恢复窗口。")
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
