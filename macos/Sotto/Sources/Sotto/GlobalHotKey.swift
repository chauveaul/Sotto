import AppKit
import Carbon.HIToolbox
import SottoCore

/// A Carbon global hotkey supporting press AND release (for toggle, auto-stop,
/// and hold-to-talk) with zero Accessibility or Input Monitoring permissions.
final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let onKeyDown: @MainActor () -> Void
    private let onKeyUp: @MainActor () -> Void
    private(set) var isRegistered = false
    private(set) var currentSpec: HotKeySpec

    init(
        spec: HotKeySpec = .defaultSpec,
        onKeyDown: @escaping @MainActor () -> Void,
        onKeyUp: @escaping @MainActor () -> Void = {}
    ) {
        self.currentSpec = spec
        self.onKeyDown = onKeyDown
        self.onKeyUp = onKeyUp
        installHandler()
        _ = register(spec: spec)
    }

    @discardableResult
    func register(spec: HotKeySpec) -> Bool {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        currentSpec = spec
        let hotKeyID = EventHotKeyID(signature: OSType(0x534F_5454), id: 1)  // 'SOTT'
        let status = RegisterEventHotKey(
            spec.keyCode,
            spec.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        isRegistered = (status == noErr && hotKeyRef != nil)
        return isRegistered
    }

    private func installHandler() {
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
                var hkID = EventHotKeyID()
                GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hkID
                )
                guard hkID.signature == OSType(0x534F_5454), hkID.id == 1 else {
                    return OSStatus(eventNotHandledErr)
                }
                let me = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
                let kind = GetEventKind(event)
                if kind == UInt32(kEventHotKeyPressed) {
                    Task { @MainActor in me.onKeyDown() }
                } else if kind == UInt32(kEventHotKeyReleased) {
                    Task { @MainActor in me.onKeyUp() }
                }
                return noErr
            },
            specs.count,
            &specs,
            selfPtr,
            &handlerRef
        )
    }

    func stop() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let h = handlerRef {
            RemoveEventHandler(h)
            handlerRef = nil
        }
        isRegistered = false
    }

    deinit { stop() }

    /// Converts NSEvent modifier flags to Carbon modifier flags.
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        return m
    }
}

/// Registers a temporary Carbon Escape hotkey ONLY while recording so the user
/// can press Esc to cancel dictation from any app without needing Input Monitoring.
final class EscapeCancelHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let onEscape: @MainActor () -> Void

    init(onEscape: @escaping @MainActor () -> Void) {
        self.onEscape = onEscape
    }

    func activate() {
        guard hotKeyRef == nil else { return }
        if handlerRef == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let selfPtr = Unmanaged.passUnretained(self).toOpaque()
            InstallEventHandler(
                GetApplicationEventTarget(),
                { _, event, userData in
                    guard let userData, let event else { return noErr }
                    var hkID = EventHotKeyID()
                    GetEventParameter(
                        event,
                        EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID),
                        nil,
                        MemoryLayout<EventHotKeyID>.size,
                        nil,
                        &hkID
                    )
                    guard hkID.signature == OSType(0x534F_5454), hkID.id == 2 else {
                        return OSStatus(eventNotHandledErr)
                    }
                    let me = Unmanaged<EscapeCancelHotKey>.fromOpaque(userData).takeUnretainedValue()
                    Task { @MainActor in me.onEscape() }
                    return noErr
                },
                1,
                &spec,
                selfPtr,
                &handlerRef
            )
        }
        let hkID = EventHotKeyID(signature: OSType(0x534F_5454), id: 2)
        RegisterEventHotKey(UInt32(kVK_Escape), 0, hkID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    func deactivate() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    deinit {
        deactivate()
        if let h = handlerRef {
            RemoveEventHandler(h)
        }
    }
}
