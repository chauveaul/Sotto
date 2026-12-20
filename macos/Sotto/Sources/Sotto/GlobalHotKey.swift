import Carbon.HIToolbox

/// A Carbon global hotkey. RegisterEventHotKey needs no Accessibility or
/// Input Monitoring permission, unlike an event tap.
final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let onTrigger: @MainActor () -> Void

    /// The default shortcut, ⌃⌥D ("dictate"), next to VibeNotch's ⌃⌥N.
    static let defaultKeyCode = UInt32(kVK_ANSI_D)
    static let defaultModifiers = UInt32(controlKey | optionKey)
    static let defaultLabel = "⌃⌥D"

    init(keyCode: UInt32, modifiers: UInt32, onTrigger: @escaping @MainActor () -> Void) {
        self.onTrigger = onTrigger
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData in
                guard let userData else { return noErr }
                let me = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in me.onTrigger() }
                return noErr
            },
            1,
            &spec,
            selfPtr,
            &handlerRef
        )
        let hotKeyID = EventHotKeyID(signature: OSType(0x534F_5454), id: 1)  // 'SOTT'
        RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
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
    }

    deinit { stop() }
}
