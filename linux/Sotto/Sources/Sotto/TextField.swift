import CSottoDesktop
import CSottoUI
import CSottoWayland
import Foundation
import SottoCore
import SottoEngine

/// Reads the focused text field, inserts into it, and takes insertions back.
///
/// Text goes in the way an on-screen keyboard's does (input-method-v2), so the
/// clipboard isn't touched. Apps without that, such as X11 ones, get a paste.
@MainActor
final class TextField {
    private struct Insertion {
        var text: String
        var replaced: String
        var app: String?
        var pasted: Bool
        var inTerminal: Bool
    }

    private static let terminals: Set<String> = [
        "kitty", "alacritty", "foot", "footclient", "org.wezfurlong.wezterm", "com.mitchellh.ghostty",
        "org.gnome.console", "org.gnome.ptyxis", "org.gnome.terminal", "org.kde.konsole", "xterm", "urxvt",
        "st-256color", "xfce4-terminal", "com.raggesilver.blackbox", "dev.warp.warp", "rio", "contour",
    ]
    private static let maxContext = 120

    // Keysyms and modifiers for the synthetic keyboard.
    private static let backspace: UInt32 = 0xFF08
    private static let v: UInt32 = 0x76, z: UInt32 = 0x7A
    private static let ctrl = UInt32(SOTTO_MOD_CTRL), shift = UInt32(SOTTO_MOD_SHIFT)

    private let wayland: OpaquePointer?
    private let compositor: Compositor
    private var last: Insertion?
    private let log = Log("text")
    private var imStatus: UInt32 { wayland.map { sotto_im_get_status($0).rawValue } ?? 0 }
    private var release: DispatchWorkItem?

    init(wayland: OpaquePointer?, compositor: Compositor) {
        self.wayland = wayland
        self.compositor = compositor
    }

    // MARK: Reading

    /// Call when a recording starts. Text input stays connected until `disconnect`.
    func capture() -> FocusedTextSnapshot {
        connect()
        let window = focusedWindow()
        return read(window)
    }

    private func focusedWindow() -> FocusedWindow? {
        if let window = compositor.focusedWindow() { return window }
        guard let wayland, let appID = sotto_wl_focused_app(wayland) else { return nil }
        return FocusedWindow(appID: String(cString: appID), title: "")
    }

    private func isTerminal(_ window: FocusedWindow?) -> Bool {
        if let wayland, sotto_im_get_status(wayland) == SOTTO_IM_ACTIVE, sotto_im_field(wayland).is_terminal { return true }
        return window.map { Self.terminals.contains($0.appID.lowercased()) } ?? false
    }

    private func read(_ window: FocusedWindow?) -> FocusedTextSnapshot {
        var snapshot = FocusedTextSnapshot(
            appBundleId: window.flatMap { $0.appID.isEmpty ? nil : $0.appID }, appName: window?.title)
        var before = "", selection = "", isPassword = false, hasText = false

        if let wayland, sotto_im_get_status(wayland) == SOTTO_IM_ACTIVE {
            let field = sotto_im_field(wayland)
            isPassword = field.is_password
            if !isPassword, let surrounding = field.surrounding {
                let bytes = UnsafeRawBufferPointer(start: surrounding, count: strlen(surrounding))
                let from = min(Int(min(field.cursor, field.anchor)), bytes.count)
                let to = min(Int(max(field.cursor, field.anchor)), bytes.count)
                // Firefox doesn't say that a field is a password, but sends only dots.
                isPassword = Self.isMasked(String(decoding: bytes, as: UTF8.self))
                before = String(decoding: bytes[0..<from], as: UTF8.self)
                selection = String(decoding: bytes[from..<to], as: UTF8.self)
                hasText = true
            }
        }

        // The accessibility bus knows selections that Firefox and Qt don't tell input methods.
        var field = sotto_a11y_focused()
        defer { sotto_a11y_free(&field) }
        let sameApp = window?.pid.map { UInt32($0) == field.pid } ?? true
        if field.found, sameApp {
            isPassword = isPassword || field.is_password
            if selection.isEmpty { selection = field.selection.map { String(cString: $0) } ?? "" }
            if !hasText {
                before = field.before.map { String(cString: $0) } ?? ""
                if !selection.isEmpty, before.hasSuffix(selection) { before.removeLast(selection.count) }
            }
        }

        snapshot.isPasswordField = isPassword
        log.debug(
            "field app=\(window?.appID ?? "?") im=\(imStatus) password=\(isPassword) before=\(before.count) selected=\(selection.count) a11y=\(field.found && sameApp)")
        // Never keep text from password fields.
        guard !isPassword else { return snapshot }
        snapshot.textBeforeCursor = String(before.suffix(Self.maxContext))
        // Selected output in a terminal can't be replaced.
        if !isTerminal(window) { snapshot.selectedText = selection }
        return snapshot
    }

    private static func isMasked(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0 == "●" || $0 == "•" }
    }

    // MARK: Input method connection

    /// Only while dictating: other input methods, such as an on-screen keyboard,
    /// can't be used at the same time.
    private func connect() {
        release?.cancel()
        release = nil
        guard let wayland else { return }
        if sotto_im_get_status(wayland) != SOTTO_IM_ACTIVE {
            sotto_im_enable(wayland)
            _ = sotto_im_wait(wayland, 80)
        }
    }

    /// Lets go of text input, once the app has taken in what was sent.
    func disconnect(after seconds: Double = 0.15) {
        release?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let wayland = self.wayland else { return }
                self.release = nil
                sotto_im_disable(wayland)
            }
        }
        release = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: Inserting

    func insert(_ text: String) -> InsertOutcome {
        guard let wayland else { return .copiedOnly }
        connect()
        let window = focusedWindow()
        let inTerminal = isTerminal(window)
        var insertion = Insertion(
            text: text, replaced: read(window).selectedText, app: window?.appID, pasted: false, inTerminal: inTerminal)
        defer { disconnect() }

        // Typed line breaks would run commands in a terminal; pasted ones don't.
        let mustPaste = inTerminal && text.contains(where: \.isNewline)
        if !mustPaste, sotto_im_get_status(wayland) == SOTTO_IM_ACTIVE, sotto_im_commit(wayland, text, 0, 0) {
            log.debug("typed \(text.count), replacing \(insertion.replaced.count)")
            last = insertion
            return .inserted
        }
        // Nothing to paste into: leave the text on the clipboard instead.
        guard let window, !window.appID.isEmpty else {
            copy(text)
            last = nil
            return .copiedOnly
        }
        log.debug("pasting \(text.count), terminal=\(inTerminal)")
        insertion.pasted = true
        guard paste(text, inTerminal: inTerminal) else {
            last = nil
            return .copiedOnly
        }
        last = insertion
        return .inserted
    }

    private func paste(_ text: String, inTerminal: Bool) -> Bool {
        guard let wayland else { return false }
        sotto_clipboard_save(wayland)
        guard sotto_clipboard_set(wayland, text, true),
            sotto_wl_tap(wayland, Self.v, inTerminal ? Self.ctrl | Self.shift : Self.ctrl, 1)
        else { return false }
        // Time for the app to read the clipboard, as on macOS.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { _ = sotto_clipboard_restore(wayland) }
        return true
    }

    func copy(_ text: String) {
        if let wayland { _ = sotto_clipboard_set(wayland, text, false) }
    }

    // MARK: Undo

    func undo() -> Bool {
        guard let wayland, let insertion = last else { return false }
        let window = focusedWindow()
        // Undoing in another app would take back something the user typed there.
        guard window?.appID == insertion.app else {
            log.debug("undo: other app")
            return false
        }

        if insertion.inTerminal {
            // Ctrl+Z would suspend the running program. Pasted lines may already have run.
            guard !insertion.text.contains(where: \.isNewline) else { return false }
            guard sotto_wl_tap(wayland, Self.backspace, 0, Int32(insertion.text.count)) else { return false }
            last = nil
            return true
        }
        connect()
        let exact = !insertion.pasted && endsWith(insertion.text)
        log.debug("undo: exact=\(exact) pasted=\(insertion.pasted) restoring \(insertion.replaced.count)")
        if exact {
            // Exact: only the inserted text goes, and what it replaced comes back.
            // An app's own Ctrl+Z may take back more or less than that.
            if isChromium(window) {
                // It ignores deletions by input methods.
                _ = sotto_wl_tap(wayland, Self.backspace, 0, Int32(insertion.text.count))
            } else {
                _ = sotto_im_commit(wayland, "", UInt32(insertion.text.utf8.count), 0)
            }
            if !insertion.replaced.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    _ = sotto_im_commit(wayland, insertion.replaced, 0, 0)
                }
            }
            disconnect(after: 0.5)
        } else {
            disconnect()
            guard sotto_wl_tap(wayland, Self.z, Self.ctrl, 1) else { return false }
        }
        last = nil
        return true
    }

    /// Chromium and Electron keep their resources next to the program.
    private func isChromium(_ window: FocusedWindow?) -> Bool {
        guard let pid = window?.pid,
            let program = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe")
        else { return false }
        let folder = URL(fileURLWithPath: program).deletingLastPathComponent().path
        // Seen from inside a Flatpak's own file system.
        return ["", "/proc/\(pid)/root"].contains { FileManager.default.fileExists(atPath: "\($0)\(folder)/resources.pak") }
    }

    private func endsWith(_ text: String) -> Bool {
        guard let wayland, sotto_im_get_status(wayland) == SOTTO_IM_ACTIVE else { return false }
        let field = sotto_im_field(wayland)
        guard let surrounding = field.surrounding, field.cursor == field.anchor else { return false }
        let bytes = UnsafeRawBufferPointer(start: surrounding, count: strlen(surrounding))
        return String(decoding: bytes[0..<min(Int(field.cursor), bytes.count)], as: UTF8.self).hasSuffix(text)
    }
}
