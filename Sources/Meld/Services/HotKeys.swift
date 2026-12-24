import Carbon.HIToolbox
import Foundation
import MeldCore

@MainActor
final class HotKeys {
    private var session: HotKeySession?
    private(set) var overviewUsesZero = false

    /// Replaces all bindings. Only combinations that could not register are returned.
    func register(alternate: Bool, handler: @escaping (MeldCommand) -> Void) -> [String] {
        unregister()
        let bindings = Binding.all(alternate: alternate)
        let current = HotKeySession(handler: handler)
        guard current.install() else { return bindings.map(\.label) }
        session = current
        let reserved = systemShortcuts()
        return bindings.compactMap { binding in
            if !reserved.contains(binding.chord), current.add(binding) { return nil }
            if binding.command == .everything {
                let zero = Binding(chord: Chord(code: UInt32(kVK_ANSI_0), modifiers: binding.chord.modifiers),
                                   label: alternate ? "⌃⌥⌘0" : "⌃⌥0", command: .everything)
                if !reserved.contains(zero.chord), current.add(zero) {
                    overviewUsesZero = true
                    return nil
                }
            }
            return binding.label
        }
    }

    func unregister() {
        session = nil
        overviewUsesZero = false
    }

    private func systemShortcuts() -> Set<Chord> {
        var values: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&values) == noErr,
              let rows = values?.takeRetainedValue() as? [[String: Any]] else { return [] }

        return Set(rows.compactMap { row -> Chord? in
            guard row[kHISymbolicHotKeyEnabled] as? Bool == true,
                  let code = row[kHISymbolicHotKeyCode] as? NSNumber,
                  let modifiers = row[kHISymbolicHotKeyModifiers] as? NSNumber else { return nil }
            return Chord(code: code.uint32Value, modifiers: modifiers.uint32Value)
        })
    }
}

private struct Chord: Hashable {
    let code: UInt32
    let modifiers: UInt32
}

private struct Binding {
    let chord: Chord
    let label: String
    let command: MeldCommand

    static func all(alternate: Bool) -> [Binding] {
        var result = [Binding]()
        let prefix = alternate ? "⌃⌥⌘" : "⌃⌥"
        let flags = controlKey | optionKey | (alternate ? cmdKey : 0)
        func bind(_ key: Int, _ name: String, _ action: MeldCommand, shift: Bool = false) {
            let modifiers = flags | (shift ? shiftKey : 0)
            let chord = Chord(code: UInt32(key), modifiers: UInt32(modifiers))
            result.append(Binding(chord: chord, label: prefix + (shift ? "⇧" : "") + name, command: action))
        }

        bind(kVK_Space, "Space", .everything)
        bind(kVK_UpArrow, "↑", .zoomOut)
        bind(kVK_DownArrow, "↓", .zoomIn)
        bind(kVK_LeftArrow, "←", .neighbour(.left))
        bind(kVK_RightArrow, "→", .neighbour(.right))
        bind(kVK_UpArrow, "↑", .neighbour(.top), shift: true)
        bind(kVK_DownArrow, "↓", .neighbour(.bottom), shift: true)
        bind(kVK_ANSI_LeftBracket, "[", .back)
        bind(kVK_ANSI_RightBracket, "]", .forward)
        bind(kVK_Return, "↩", .frameWindow)
        bind(kVK_ANSI_D, "D", .toggleDesktop)
        bind(kVK_ANSI_N, "N", .splitFinder)
        bind(kVK_ANSI_T, "T", .nextTab)
        bind(kVK_ANSI_T, "T", .previousTab, shift: true)
        bind(kVK_ANSI_A, "A", .arrange)
        bind(kVK_ANSI_F, "F", .float)
        bind(kVK_ANSI_M, "M", .open)

        // ANSI number keys do not have contiguous virtual key codes.
        let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                      kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        for (index, code) in digits.enumerated() {
            let slot = index + 1
            bind(code, String(slot), .view(slot))
            bind(code, String(slot), .saveView(slot), shift: true)
        }
        return result
    }
}

/// Owns the Carbon references and their user data for exactly one registration.
private final class HotKeySession {
    private static let signature: OSType = 0x4D656C64 // Meld
    private let handler: (MeldCommand) -> Void
    private var eventHandler: EventHandlerRef?
    private var registrations: [(reference: EventHotKeyRef, command: MeldCommand)] = []

    init(handler: @escaping (MeldCommand) -> Void) {
        self.handler = handler
    }

    func install() -> Bool {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &key
            )
            guard status == noErr, key.signature == HotKeySession.signature else {
                return OSStatus(eventNotHandledErr)
            }

            let session = Unmanaged<HotKeySession>.fromOpaque(context).takeUnretainedValue()
            let index = Int(key.id)
            guard session.registrations.indices.contains(index) else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async { [weak session] in
                guard let session else { return }
                session.handler(session.registrations[index].command)
            }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &eventHandler) == noErr
    }

    func add(_ binding: Binding) -> Bool {
        var reference: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: UInt32(registrations.count))
        let status = RegisterEventHotKey(
            binding.chord.code, binding.chord.modifiers, id,
            GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reference
        )
        guard status == noErr, let reference else { return false }
        registrations.append((reference, binding.command))
        return true
    }

    deinit {
        if let eventHandler { RemoveEventHandler(eventHandler) }
        for registration in registrations { UnregisterEventHotKey(registration.reference) }
    }
}
