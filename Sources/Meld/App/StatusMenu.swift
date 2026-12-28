import AppKit
import MeldCore

@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let store: MeldStore
    private let updates: SoftwareUpdates?
    private var actions: [() -> Void] = []

    init(_ store: MeldStore, updates: SoftwareUpdates?) {
        self.store = store
        self.updates = updates
        super.init()
        item.button?.image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: "Meld")
        item.button?.toolTip = "Meld"
        updates?.onReminderChange = { [weak button = item.button] version in
            let symbol = version == nil ? "square.on.square" : "square.and.arrow.down"
            let label = version.map { "Meld \($0) 可用" } ?? "Meld"
            button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button?.toolTip = label
        }
        item.menu = NSMenu()
        item.menu?.delegate = self
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        store.selectDisplayAtPointer()
        actions = []
        menu.removeAllItems()

        func add(_ label: String, symbol: String? = nil, enabled: Bool = true,
                 to parent: NSMenu? = nil, action: @escaping () -> Void) {
            let entry = (parent ?? menu).addItem(withTitle: label, action: #selector(run(_:)), keyEquivalent: "")
            entry.tag = actions.count
            entry.target = self
            entry.isEnabled = enabled
            if let symbol { entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            actions.append(action)
        }

        add("打开 Meld", symbol: "macwindow") { [weak store] in
            store?.page = .groups
            store?.present()
        }
        add("合并窗口…", symbol: "square.on.square") { [weak store] in
            store?.openMerge()
        }

        if store.authorized {
            let focusedID = store.access.focusedID()
            if let focusedID, let window = store.window(focusedID), window.onScreen,
               let display = store.displays.owner(of: window.frame) {
                store.selected = display.id
                store.focused = focusedID
            }
            let groups = store.visibleGroups
            if !groups.isEmpty {
                menu.addItem(.separator())
                if let group = store.activeGroup {
                    let isSplit = group.split != nil
                    add(isSplit ? "结束并排显示" : "并排显示", symbol: "rectangle.split.2x1") { [weak store] in
                        store?.toggleSplit(group.id)
                    }
                    add(group.zoomed ? "还原窗口组" : "放大窗口组",
                        symbol: group.zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") { [weak store] in
                        store?.toggleZoom(group.id, activate: true)
                    }
                    add("下一个标签", symbol: "arrow.right") { [weak store] in
                        store?.switchTab(step: 1, in: group.id, activate: true)
                    }
                    add("上一个标签", symbol: "arrow.left") { [weak store] in
                        store?.switchTab(step: -1, in: group.id, activate: true)
                    }
                    if let current = store.window(group.active) {
                        add("移出「\(current.appName.prefix(20))」", symbol: "arrow.up.right.square") { [weak store] in
                            store?.detach(current.id, activate: true)
                        }
                    }
                    add("解散当前窗口组", symbol: "rectangle.stack.badge.minus") { [weak store] in
                        store?.dissolveGroup(group.id)
                    }
                }
                if groups.count > 1 {
                    add("解散全部窗口组", symbol: "xmark.square") { [weak store] in
                        store?.dissolveAll()
                    }
                }
            }
        }

        menu.addItem(.separator())
        add("偏好设置…", symbol: "gearshape") { [weak store] in
            store?.page = .preferences
            store?.present()
        }
        if let updates { menu.addItem(updates.makeMenuItem()) }
        menu.addItem(withTitle: "退出 Meld", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func run(_ item: NSMenuItem) {
        guard actions.indices.contains(item.tag) else { return }
        actions[item.tag]()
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
