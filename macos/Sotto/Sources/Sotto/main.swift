import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: DictationController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = DictationController()
        controller.start()
        self.controller = controller
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.shutdown()
    }
}

// Top-level code in main.swift runs on the main thread.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    // No Dock icon or menu bar: Sotto lives in the notch, like VibeNotch.
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
