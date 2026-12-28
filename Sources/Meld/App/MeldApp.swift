import AppKit
import SwiftUI

@main @MainActor
final class MeldApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store = MeldStore()
    private lazy var updates = SoftwareUpdates.startIfConfigured()
    private var menu: StatusMenu?
    private var control: NSWindow?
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
        menu = StatusMenu(store, updates: updates)
        NSApp.mainMenu = StatusMenu.mainMenu()
        store.start()
        // A background update should leave the current app in front.
        if !CommandLine.arguments.contains("--background") { show() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }

    private func show() {
        if control == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "Meld"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 820, height: 560)
            window.delegate = self
            let content = NSHostingView(rootView: ControlCenter(store: store).environment(updates))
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
