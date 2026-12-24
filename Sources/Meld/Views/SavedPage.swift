import MeldCore
import SwiftUI

struct SavedPage: View {
    let store: MeldStore
    @State private var editing: Int?
    @State private var name = ""
    @State private var deleting: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(store.authorized ? "每台显示器可保存 9 个视图。切换视图时，只会排列仍在运行的窗口。" :
                    "试着保存当前布局，再切换到其他视图。演示视图会在连接桌面或退出时清空。")
                .font(.callout).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 15), count: 3), spacing: 16) {
                ForEach(1...9, id: \.self) { number in
                    let saved = store.space.views[number]
                    let current = saved?.state == store.state
                    VStack(spacing: 9) {
                        Button {
                            if saved == nil {
                                store.save(number)
                            } else {
                                store.recall(number)
                            }
                        } label: {
                            ZStack {
                                if let saved {
                                    Dusk()
                                    Miniature(state: saved.state, gap: 4, apps: store.desktop.references.mapValues(\.app)
                                        .merging(Dictionary(uniqueKeysWithValues: store.items.map { ($0.id, $0.bundleID) })) { _, app in app })
                                        .foregroundStyle(.white).padding(12)
                                } else {
                                    RoundedRectangle(cornerRadius: 12).fill(.primary.opacity(0.025))
                                    RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.35), style: .init(dash: [5, 4]))
                                    VStack(spacing: 7) {
                                        Image(systemName: "plus").font(.system(size: 16, weight: .medium))
                                        Text("保存当前视图").font(.callout)
                                    }.foregroundStyle(.secondary)
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .frame(height: 108)
                            .overlay { if current { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.iris, lineWidth: 2) } }
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .accessibilityLabel(saved.map { "恢复「\($0.name)」" } ?? "保存到视图 \(number)")
                        HStack(spacing: 6) {
                            Text(saved?.name ?? "视图 \(number)").lineLimit(1).font(.system(size: 13, weight: .medium))
                                .foregroundStyle(current ? Color.iris : .primary)
                            Spacer()
                            if saved != nil {
                                Menu {
                                    Button("覆盖为当前布局") { store.save(number) }
                                    Button("重命名") { name = saved?.name ?? ""; editing = number }
                                    Button("删除", role: .destructive) { deleting = number }
                                } label: { Image(systemName: "ellipsis") }
                                .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
                            }
                            Text(store.options.prefix + String(number)).font(.caption).foregroundStyle(.secondary)
                        }.frame(height: 20)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .alert("重命名视图", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("视图名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") { if let editing { store.rename(editing, to: name) } }
        }
        .alert("删除这个视图？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { if let deleting { store.removeView(deleting) } }
        }
    }
}
