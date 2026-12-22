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

    /// Supports Finder "Open With Sotto" or dropping an audio file onto Sotto.app.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let first = urls.first else { return }
        controller?.transcribeAudioFile(url: first)
    }
}

// Top-level code in main.swift runs on the main thread.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    // No Dock icon: Sotto lives in the notch and/or menu bar.
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
