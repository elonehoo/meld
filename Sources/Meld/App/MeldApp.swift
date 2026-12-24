import AppKit
import SwiftUI
import MeldCore

@main @MainActor
final class MeldApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store = MeldStore()
    private var menu: StatusMenu?
    private var control: NSWindow?
    private var pending = [MeldCommand]()
    private var termination: DispatchSourceSignal?

    static func main() {
        let app = NSApplication.shared
        let delegate = MeldApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGTERM, SIG_IGN)
        termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termination?.setEventHandler { NSApp.terminate(nil) }
        termination?.resume()
        store.present = { [weak self] in self?.show() }
        store.dismissControl = { [weak self] in
            self?.control?.orderOut(nil)
            self?.store.controlVisible = false
        }
        menu = StatusMenu(store)
        NSApp.mainMenu = StatusMenu.mainMenu()
        store.start()
        if pending.isEmpty {
            show()
        } else {
            pending.forEach { store.external($0) }
            pending = []
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let command = MeldCommand(url: url) else { continue }
            if menu == nil { pending.append(command) } else { store.external(command) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }

    private func show() {
        if control == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 952, height: 680),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "Meld"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 865, height: 622)
            window.delegate = self
            let content = NSHostingView(rootView: ControlCenter(store: store))
            content.sizingOptions = [.minSize]
            window.contentView = content
            window.center()
            window.setFrameAutosaveName("Meld.ControlCenter")
            control = window
        }
        store.controlVisible = true
        NSApp.activate(ignoringOtherApps: true)
        control?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { store.controlVisible = false }
    func windowDidBecomeKey(_ notification: Notification) { store.controlVisible = true }
    func windowDidResignKey(_ notification: Notification) { store.controlVisible = false }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { store.stop() }
}
