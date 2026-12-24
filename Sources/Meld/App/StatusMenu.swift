import AppKit
import MeldCore

@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let store: MeldStore
    private var commands: [MeldCommand] = []

    init(_ store: MeldStore) {
        self.store = store
        super.init()
        item.button?.image = NSImage(systemSymbolName: "rectangle.split.2x1.fill", accessibilityDescription: "Meld")
        item.button?.toolTip = "Meld"
        item.menu = NSMenu()
        item.menu?.delegate = self
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        store.selectDisplayAtPointer()
        commands = []
        menu.removeAllItems()
        func add(_ label: String, _ command: MeldCommand, _ symbol: String? = nil,
                 to parent: NSMenu? = nil) {
            let entry = (parent ?? menu).addItem(withTitle: label, action: #selector(run(_:)), keyEquivalent: "")
            entry.tag = commands.count
            entry.target = self
            if let symbol { entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            commands.append(command)
        }
        func group(_ label: String, symbol: String) -> NSMenu {
            let parent = menu.addItem(withTitle: label, action: nil, keyEquivalent: "")
            parent.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            let child = NSMenu(title: label)
            parent.submenu = child
            return child
        }
        add("打开 Meld", .open, "macwindow")
        let merge = menu.addItem(withTitle: "合并窗口…", action: #selector(mergeWindows), keyEquivalent: "")
        merge.target = self
        merge.image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: nil)
        if store.authorized {
            menu.addItem(.separator())
            add("排列所有窗口", .arrange, "square.grid.2x2")
            add("全部浮动", .floatAll, "square.on.square")
            let moves = group("当前窗口", symbol: "rectangle.split.2x1")
            add("聚焦", .frameWindow, to: moves)
            add("恢复浮动", .float, to: moves)
            moves.addItem(.separator())
            for (label, edge) in [("停靠到左侧", DockEdge.left), ("停靠到右侧", .right),
                                  ("停靠到上方", .top), ("停靠到下方", .bottom), ("合并为标签", .center)] {
                add(label, .dock(edge), to: moves)
            }
            add("下一个标签", .nextTab, to: moves)
            add("上一个标签", .previousTab, to: moves)
            menu.addItem(.separator())
            add("显示全部", .everything, "arrow.down.right.and.arrow.up.left")
            add("后退", .back, "chevron.left")
            add("前进", .forward, "chevron.right")
            let views = group("已存视图", symbol: "bookmark")
            let save = group("保存视图", symbol: "bookmark.fill")
            for i in 1...9 {
                let name = store.space.views[i]?.name ?? "未使用"
                add("\(i)   \(String(name.prefix(25)))", .view(i), to: views)
                add("\(i)   \(String(name.prefix(25)))", .saveView(i), to: save)
            }
        }
        menu.addItem(.separator())
        add("偏好设置…", .settings(nil), "gearshape")
        menu.addItem(withTitle: "退出 Meld", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func run(_ item: NSMenuItem) {
        guard commands.indices.contains(item.tag) else { return }
        store.external(commands[item.tag])
    }

    @objc private func mergeWindows() {
        store.page = .layout
        store.present()
        store.showingMerge = true
    }

    static func mainMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu(title: "Meld")
        app.addItem(withTitle: "关于 Meld", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(withTitle: "退出 Meld", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "Meld", action: nil, keyEquivalent: "").submenu = app
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
        return main
    }
}
