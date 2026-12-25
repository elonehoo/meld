import AppKit
import SwiftUI

struct MergeSheet: View {
    let store: MeldStore
    @Binding var mergedWindow: String?
    @Environment(\.dismiss) private var dismiss
    @State private var checked = [String]()
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "square.on.square").font(.title2).foregroundStyle(Color.iris)
                Text("合并窗口").font(.title2.bold())
                Spacer()
                if store.authorized {
                    IconButton(name: "arrow.clockwise", help: "刷新窗口列表") { store.refresh() }
                }
            }
            if store.authorized {
                selection
            } else {
                authorization
            }
        }
        .padding(24)
        .frame(width: 488)
        .tint(.iris)
        .onAppear {
            store.refresh()
            if let seed = store.mergeSeed, store.visibleIDs.contains(seed), !checked.contains(seed) {
                checked = [seed]
            }
        }
        .onChange(of: store.visibleIDs) { _, available in
            checked.removeAll { !available.contains($0) }
        }
        .onChange(of: store.authorized) { _, _ in checked = []; failed = false }
    }

    @ViewBuilder private var authorization: some View {
        Text("Meld 现在只能控制演示窗口。合并不同应用的真实窗口，需要 macOS 授予当前版本窗口控制权限。")
            .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 10) {
            Text("已打开开关，仍看到这个提示？").font(.headline)
            Text("在「隐私与安全性」的「设备控制和数据访问」或「辅助功能」中，选中旧的 Meld，点击减号移除。再用加号添加下方的 Meld.app 并开启。")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            Button {
                let folder = Bundle.main.bundleURL.deletingLastPathComponent()
                NSWorkspace.shared.open(folder, configuration: NSWorkspace.OpenConfiguration())
            } label: {
                Label("打开当前 Meld.app 所在文件夹", systemImage: "folder")
            }
            .buttonStyle(.link)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).background(Color.iris.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        Text("授权生效后，这里会自动显示你的窗口。").font(.callout).foregroundStyle(.secondary)
        HStack {
            Button("仅合并演示窗口") { store.mergeDemoWindows(); dismiss() }.buttonStyle(.link)
            Spacer()
            cancel
            Button("打开系统设置") { WindowAccess.requestPermission() }.buttonStyle(CapsuleAction(primary: true))
        }
    }

    @ViewBuilder private var selection: some View {
        let items = store.items
        Text("选择至少两个窗口。外框沿用第一个窗口的位置和大小，可以整体缩放或并排查看。")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
            Text(store.screen.name).lineLimit(1).font(.headline)
            Spacer()
            Button(checked.count == items.count ? "取消全选" : "全选") {
                checked = checked.count == items.count ? [] : items.map(\.id)
                failed = false
            }.buttonStyle(.link).disabled(items.isEmpty)
        }
        if items.isEmpty {
            Text("这台显示器上没有可合并的窗口。请打开普通窗口，退出全屏并取消最小化后再试。")
                .foregroundStyle(.secondary).padding(16)
                .frame(maxWidth: .infinity, minHeight: 96)
                .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(items) { item in
                        windowRow(item)
                    }
                }
            }
            .frame(height: CGFloat(min(6, items.count)) * 54)
        }
        if failed {
            Text("窗口已关闭或权限发生变化，请确认列表后再合并。").foregroundStyle(.orange)
        } else if items.count == 1 {
            Text("还需一个可调整大小的窗口。全屏、最小化和已排除的应用不会列出。")
                .font(.callout).foregroundStyle(.secondary)
        }
        HStack {
            Text("已选 \(checked.count) 个窗口").font(.callout).foregroundStyle(.secondary)
            Spacer()
            cancel
            Button("合并窗口") {
                if store.mergeWindows(checked) {
                    mergedWindow = checked.first
                    dismiss()
                } else { failed = true }
            }
            .buttonStyle(CapsuleAction(primary: true))
            .disabled(checked.count < 2)
            .opacity(checked.count < 2 ? 0.45 : 1)
        }
    }

    private func windowRow(_ item: ManagedWindow) -> some View {
        let picked = checked.contains(item.id)
        return Button {
            failed = false
            if picked { checked.removeAll { $0 == item.id } }
            else { checked.append(item.id) }
        } label: {
            HStack(spacing: 10) {
                AppIcon(app: item.bundleID, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.appName).fontWeight(.medium).lineLimit(1)
                    if !item.title.isEmpty && item.title != item.appName {
                        Text(item.title).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if checked.first == item.id {
                    Text("首先显示").font(.caption).foregroundStyle(Color.iris)
                }
                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(picked ? Color.iris : Color.secondary.opacity(0.6))
                    .font(.title3)
            }
            .padding(.horizontal, 12).frame(height: 52).contentShape(Rectangle())
            .background(picked ? Color.iris.opacity(0.12) : Color.primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private var cancel: some View {
        Button("取消") { dismiss() }.buttonStyle(CapsuleAction()).keyboardShortcut(.cancelAction)
    }
}
