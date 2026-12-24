import AppKit
import MeldCore

/// Only mouse input is intercepted. A passive NSEvent monitor would also let
/// the original application zoom its window or start its own selection.
@MainActor
final class PointerGestures {
    private unowned let store: MeldStore
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var start: CGPoint?
    private var consuming = false
    private var pickedDisplay: Display?

    init(store: MeldStore) { self.store = store }

    func startWatching() {
        guard tap == nil else { return }
        let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        let ref = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, ref in
                guard let ref else { return Unmanaged.passUnretained(event) }
                let router = Unmanaged<PointerGestures>.fromOpaque(ref).takeUnretainedValue()
                let handled = MainActor.assumeIsolated { router.handle(type, event) }
                return handled ? nil : Unmanaged.passUnretained(event)
            }, userInfo: ref) else { return }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
        reset()
    }

    private func reset() {
        start = nil
        pickedDisplay = nil
        consuming = false
        store.overlays.hidePreview()
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reset()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard store.authorized, !store.stopped else { return false }
        if !consuming && type != .leftMouseDown { return false }
        let location = event.location
        let point = CGPoint(x: location.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - location.y)
        if type == .leftMouseDown {
            if consuming { reset() }
            guard !NSApp.isActive, let display = store.displays.first(where: { $0.frame.contains(point) }),
                  let plan = store.arrangement.plans[display.id], !plan.active.isEmpty else { return false }
            let flags = event.flags.intersection([.maskShift, .maskCommand, .maskControl, .maskAlternate])
            if store.options.frameDrag, flags == [.maskCommand, .maskShift], plan.active.count > 1,
               let top = store.windows.first(where: { $0.onScreen && $0.frame.contains(point) }),
               plan.active.contains(top.id) {
                start = point
                pickedDisplay = display
                consuming = true
                return true
            }
            guard store.options.doubleClick, flags.isEmpty,
                  event.getIntegerValueField(.mouseEventClickState) == 2,
                  plan.targets.values.contains(where: { $0.contains(point) && point.y > $0.maxY - 55 }),
                  let id = store.access.titleBarWindow(at: point), plan.active.contains(id) else { return false }
            consuming = true
            DispatchQueue.main.async { [weak store] in
                store?.selected = display.id
                store?.focus(id, activate: true)
            }
            return true
        }
        defer { if type == .leftMouseUp { reset() } }
        if let start, let display = pickedDisplay, let plan = store.arrangement.plans[display.id] {
            let rect = CGRect(x: min(point.x, start.x), y: min(point.y, start.y),
                              width: abs(point.x - start.x), height: abs(point.y - start.y)).intersection(display.usable)
            if type == .leftMouseDragged {
                store.overlays.preview(rect, tabs: false, framing: true)
            } else if rect.width > 12 && rect.height > 12 {
                DispatchQueue.main.async { [weak store] in
                    store?.selected = display.id
                    store?.frame(rect, projection: plan.layout, activate: true)
                }
            }
        }
        return consuming
    }
}
