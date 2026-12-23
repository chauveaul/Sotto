import CSottoDesktop
import CSottoUI
import CSottoWayland
import Foundation
import SottoCore
import SottoEngine

/// The dictation shortcut, and Esc while recording. Uses whichever way the
/// compositor offers: niri's keyboard monitor, or the xx-hotkey protocol.
@MainActor
final class Hotkeys {
    enum Problem: Equatable {
        /// Another shortcut uses this combination.
        case taken
        case refused(String)
        /// The compositor has no way for apps to register shortcuts.
        case unsupported
    }

    private(set) var problem: Problem?
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    var onEscape: (() -> Void)?
    var onProblemChanged: (() -> Void)?

    private enum Route { case niri, protocolV1, none }
    private static let main: Int32 = 1, escape: Int32 = 2

    private let wayland: OpaquePointer?
    private let compositor: Compositor
    private var route = Route.none
    private var spec: LinuxHotKeySpec
    private var escapeActive = false
    private var isPaused = false
    private var retry: DispatchWorkItem?

    init(wayland: OpaquePointer?, compositor: Compositor, spec: LinuxHotKeySpec) {
        self.wayland = wayland
        self.compositor = compositor
        self.spec = spec
    }

    func start() {
        compositor.onEscape = { [weak self] in
            guard let self, self.escapeActive else { return }
            self.onEscape?()
        }
        // The keys may have been given up by the user's own binds.
        compositor.onConfigReloaded = { [weak self] in
            guard let self, self.problem == .taken, !self.isPaused else { return }
            self.apply()
        }
        if case .niri = compositor.kind, grab() {
            route = .niri
        } else if let wayland, sotto_wl_has_hotkeys(wayland) {
            route = .protocolV1
            bind()
        } else {
            apply()
        }
        Log("hotkeys").notice("using \(description)")
    }

    var description: String {
        switch route {
        case .niri: return "niri key grabs"
        case .protocolV1: return "the hotkey protocol"
        case .none: return "none"
        }
    }

    func register(_ new: LinuxHotKeySpec) {
        guard new != spec else { return }
        spec = new
        apply()
    }

    /// Lets go of the shortcut, so it can be typed into the shortcut field.
    func setPaused(_ paused: Bool) {
        isPaused = paused
        if paused {
            switch route {
            case .niri: _ = sotto_keys_grab(nil, 0, nil, nil)
            case .protocolV1: sotto_hotkey_unbind(wayland, Self.main)
            case .none: break
            }
        } else {
            apply()
        }
    }

    private func apply() {
        switch route {
        case .niri: setProblem(grab() ? nil : .unsupported)
        case .protocolV1: bind()
        case .none: setProblem(spec == .off ? nil : .unsupported)
        }
    }

    func setEscape(_ active: Bool) {
        guard escapeActive != active else { return }
        escapeActive = active
        switch route {
        case .niri: _ = grab()
        case .protocolV1, .none:
            if active { _ = compositor.bindEscape() } else { compositor.unbindEscape() }
        }
    }

    func stop() {
        setEscape(false)
        setPaused(true)
    }

    // MARK: niri

    private func grab() -> Bool {
        var grabs: [sotto_key_grab] = []
        var plain: UInt32 = 0, shifted: UInt32 = 0
        if spec != .off, ui_keysyms(spec.key, &plain, &shifted) {
            // XKB's own bits.
            let bits: [LinuxHotKeySpec.Modifier: UInt32] = [.shift: 1, .ctrl: 4, .alt: 8, .super: 64]
            let mask = spec.modifiers.reduce(0) { $0 | bits[$1]! }
            grabs.append(sotto_key_grab(id: Self.main, keysym: plain, shifted_keysym: shifted, modifiers: mask))
        }
        if escapeActive, ui_keysyms("Escape", &plain, &shifted) {
            grabs.append(sotto_key_grab(id: Self.escape, keysym: plain, shifted_keysym: plain, modifiers: 0))
        }
        return sotto_keys_grab(
            grabs, Int32(grabs.count),
            { context, id, pressed in onMain(context, Hotkeys.self) { $0.key(id, pressed) } },
            Unmanaged.passUnretained(self).toOpaque())
    }

    private func key(_ id: Int32, _ pressed: Bool) {
        if id == Self.escape {
            if pressed, escapeActive { onEscape?() }
        } else if pressed {
            hideAltTap()
            onPress?()
        } else {
            onRelease?()
        }
    }

    /// The app never sees the shortcut's last key, only Alt going down and up: in many
    /// apps that moves the focus to the menu bar. Another key in between prevents it.
    private func hideAltTap() {
        guard spec.modifiers.contains(.alt), let wayland else { return }
        // Both Ctrl keys: Hyprland drops a key that is already held down.
        let controlL: UInt32 = 0xFFE3, controlR: UInt32 = 0xFFE4
        _ = sotto_wl_tap(wayland, controlL, 0, 1)
        _ = sotto_wl_tap(wayland, controlR, 0, 1)
    }

    // MARK: xx-hotkey-v1

    private func bind() {
        guard spec != .off else {
            sotto_hotkey_unbind(wayland, Self.main)
            setProblem(nil)
            return
        }
        var plain: UInt32 = 0, shifted: UInt32 = 0
        guard ui_keysyms(spec.key, &plain, &shifted) else {
            setProblem(.refused("Unknown key"))
            return
        }
        let bits: [LinuxHotKeySpec.Modifier: Int] = [
            .shift: SOTTO_MOD_SHIFT, .ctrl: SOTTO_MOD_CTRL, .alt: SOTTO_MOD_ALT, .super: SOTTO_MOD_SUPER,
        ].mapValues { Int($0) }
        let mask = spec.modifiers.reduce(0) { $0 | bits[$1]! }
        sotto_hotkey_bind(wayland, Self.main, plain, UInt32(mask), "Dictate with Sotto")
    }

    func hotkeyEvent(_ id: Int32, _ pressed: Bool) { key(id, pressed) }

    func hotkeyStatus(_ status: sotto_hotkey_status, _ message: String?) {
        retry?.cancel()
        switch status {
        case SOTTO_HOTKEY_BOUND: setProblem(nil)
        case SOTTO_HOTKEY_TAKEN: setProblem(.taken)
        case SOTTO_HOTKEY_REVOKED:
            // Happens when the compositor reloads its config; it may be free again.
            setProblem(.taken)
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.bind() } }
            retry = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
        default: setProblem(.refused(message ?? "The compositor refused it"))
        }
    }

    private func setProblem(_ new: Problem?) {
        guard problem != new else { return }
        problem = new
        onProblemChanged?()
    }

    /// What to add to the compositor's config when Sotto can't register the shortcut itself.
    var manualBind: String {
        let spec = self.spec == .off ? .defaultSpec : self.spec
        let chord = spec.modifiers.map(\.label).joined(separator: "+")
        let key = spec.key.count == 1 ? spec.key.uppercased() : spec.key
        switch compositor.kind {
        case .niri: return "\(chord)+\(key) { spawn \"sotto\" \"toggle\"; }"
        default: return "\(chord)+\(key) → sotto toggle"
        }
    }
}
