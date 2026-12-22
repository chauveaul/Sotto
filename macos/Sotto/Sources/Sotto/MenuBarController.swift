import AppKit
import SottoCore

/// Optional macOS menu bar status item (always shown in Menu Bar Only mode,
/// or whenever `showMenuBarIcon` is enabled) providing quick access to Dictate,
/// Mode/Tone switching, Audio File Transcription, and Settings.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private weak var controller: DictationController?

    init(controller: DictationController) {
        self.controller = controller
        super.init()
    }

    func update(visible: Bool, state: DictationState) {
        if visible {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                let menu = NSMenu()
                menu.delegate = self
                item.menu = menu
                statusItem = item
            }
            if let button = statusItem?.button {
                let symbolName: String
                switch state {
                case .recording: symbolName = "record.circle.fill"
                case .transcribing: symbolName = "waveform.circle.fill"
                default: symbolName = "waveform"
                }
                let isRecording: Bool
                if case .recording = state { isRecording = true } else { isRecording = false }
                let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Sotto")
                img?.isTemplate = !isRecording
                button.image = img
                button.contentTintColor = isRecording ? .systemRed : nil
            }
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let controller else { return }
        let settings = controller.settings

        let isRec: Bool = {
            if case .recording = controller.state { return true }
            return false
        }()

        let dictateTitle = isRec
            ? "Stop & Insert (\(settings.hotKey.label))"
            : "Dictate (\(settings.hotKey.label))"
        let dictateItem = NSMenuItem(title: dictateTitle, action: #selector(toggleDictation), keyEquivalent: "")
        dictateItem.target = self
        menu.addItem(dictateItem)

        if isRec {
            let cancelItem = NSMenuItem(title: "Cancel Recording (Esc)", action: #selector(cancelDictation), keyEquivalent: "")
            cancelItem.target = self
            menu.addItem(cancelItem)
        }

        let fileItem = NSMenuItem(title: "Transcribe Audio File…", action: #selector(transcribeFile), keyEquivalent: "")
        fileItem.target = self
        menu.addItem(fileItem)

        menu.addItem(.separator())

        // Recording mode submenu
        let modeMenu = NSMenu()
        for mode in RecordingMode.allCases {
            let item = NSMenuItem(title: mode.displayName, action: #selector(selectMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (settings.recordingMode == mode) ? .on : .off
            modeMenu.addItem(item)
        }
        let modeRoot = NSMenuItem(title: "Recording Mode", action: nil, keyEquivalent: "")
        modeRoot.submenu = modeMenu
        menu.addItem(modeRoot)

        // Default tone submenu
        let toneMenu = NSMenu()
        for tone in StyleTone.allCases {
            let item = NSMenuItem(title: tone.displayName, action: #selector(selectTone(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tone.rawValue
            item.state = (settings.defaultTone == tone) ? .on : .off
            toneMenu.addItem(item)
        }
        let toneRoot = NSMenuItem(title: "Default Tone", action: nil, keyEquivalent: "")
        toneRoot.submenu = toneMenu
        menu.addItem(toneRoot)

        // Active ASR model submenu
        let modelMenu = NSMenu()
        for model in settings.installedAsrModels {
            let item = NSMenuItem(title: model.displayName, action: #selector(selectAsrModel(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = model.id
            item.state = (settings.activeAsrModelId == model.id) ? .on : .off
            modelMenu.addItem(item)
        }
        let modelRoot = NSMenuItem(title: "Speech Model", action: nil, keyEquivalent: "")
        modelRoot.submenu = modelMenu
        menu.addItem(modelRoot)

        let liveItem = NSMenuItem(title: "Live Preview Above Cursor", action: #selector(toggleLivePreview), keyEquivalent: "")
        liveItem.target = self
        liveItem.state = settings.liveTranscription ? .on : .off
        menu.addItem(liveItem)

        menu.addItem(.separator())

        if !controller.micGranted {
            let micItem = NSMenuItem(title: "Allow Microphone…", action: #selector(allowMic), keyEquivalent: "")
            micItem.target = self
            menu.addItem(micItem)
        }
        if !controller.axTrusted {
            let axItem = NSMenuItem(title: "Allow Pasting (Accessibility)…", action: #selector(allowAx), keyEquivalent: "")
            axItem.target = self
            menu.addItem(axItem)
        }

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Sotto", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func toggleDictation() { controller?.toggle() }
    @objc private func cancelDictation() { controller?.cancel() }
    @objc private func transcribeFile() { controller?.openAudioFilePicker() }
    @objc private func allowMic() { controller?.requestMicrophone() }
    @objc private func allowAx() { controller?.requestAccessibility() }
    @objc private func openSettings() { controller?.openSettings() }
    @objc private func quitApp() { NSApp.terminate(nil) }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = RecordingMode(rawValue: raw) else { return }
        controller?.updateSettings { $0.recordingMode = mode }
    }

    @objc private func selectTone(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let tone = StyleTone(rawValue: raw) else { return }
        controller?.updateSettings { $0.defaultTone = tone }
    }

    @objc private func selectAsrModel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        controller?.selectAsrModel(id: id)
    }

    @objc private func toggleLivePreview() {
        controller?.updateSettings { $0.liveTranscription.toggle() }
    }
}
