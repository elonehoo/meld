import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let number = Int(CommandLine.arguments[1])!
// Seconds this app needs whenever one of its windows gets another frame.
let work = CommandLine.arguments.count > 2 ? Double(CommandLine.arguments[2])! : 0
var windows = [NSWindow]()
if work > 0 {
    // The benchmark sends one byte to simulate an unresponsive app on demand.
    DispatchQueue.global().async {
        if !FileHandle.standardInput.readData(ofLength: 1).isEmpty {
            DispatchQueue.main.async {
                Thread.sleep(forTimeInterval: 2)
                FileHandle.standardOutput.write(Data(String(ProcessInfo.processInfo.systemUptime).utf8))
            }
        }
    }
    for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in Thread.sleep(forTimeInterval: work) }
    }
}
for i in 0..<number {
    let frame = NSRect(x: 65 + i * 320, y: 80 + i * 180, width: 290, height: 140)
    let window = NSWindow(contentRect: frame, styleMask: [.titled, .miniaturizable, .closable, .resizable],
                          backing: .buffered, defer: false)
    window.title = number == 1 ? (CommandLine.arguments.dropFirst(3).first ?? "文稿") : "笔记 \(i + 1)"
    let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
    view.wantsLayer = true
    view.layer?.backgroundColor = (number == 1 ? NSColor.systemBlue : NSColor.systemTeal).withAlphaComponent(0.06).cgColor
    let label = NSTextField(labelWithString: number == 1 ? "项目文稿" : "随手记")
    label.font = .systemFont(ofSize: 24, weight: .bold)
    let field = NSTextField(string: number == 1 ? "编辑文稿" : "添加一条笔记")
    field.isBordered = false
    field.drawsBackground = false
    field.font = .systemFont(ofSize: 15)
    field.textColor = .secondaryLabelColor
    for control in [label, field] {
        control.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(control)
        control.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 22).isActive = true
    }
    label.topAnchor.constraint(equalTo: view.topAnchor, constant: 26).isActive = true
    field.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 14).isActive = true
    window.contentView = view
    window.makeFirstResponder(nil)
    window.isReleasedWhenClosed = false
    window.orderFrontRegardless()
    windows.append(window)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 25) { app.terminate(nil) }
app.run()
