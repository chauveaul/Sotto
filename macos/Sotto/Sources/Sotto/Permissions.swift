import AVFoundation
import AppKit
import ApplicationServices

/// The two macOS privacy permissions dictation needs.
///
/// - Microphone (TCC "Microphone"): to record. macOS asks the first time and
///   shows the NSMicrophoneUsageDescription from Info.plist; without that key
///   the app would be killed on first access.
/// - Accessibility (TCC "Accessibility"): to type the result into the app you
///   were using, by posting ⌘V. Without it Sotto still works and leaves the
///   text on the clipboard.
///
/// The hotkey uses Carbon's RegisterEventHotKey and the hover uses mouse-moved
/// monitors, so neither Input Monitoring nor Screen Recording is needed.
enum Permissions {
    static var microphone: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    static func requestMicrophone(_ done: @escaping @MainActor (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            Task { @MainActor in done(granted) }
        }
    }

    static var accessibilityTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt that offers to open Accessibility settings.
    static func promptAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openMicrophoneSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    private static func open(_ s: String) {
        if let url = URL(string: s) { NSWorkspace.shared.open(url) }
    }
}
