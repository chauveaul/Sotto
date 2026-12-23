import CSottoDesktop
import CSottoUI
import Foundation
import SottoCore

/// The tray icon, with the same menu as the macOS menu bar icon.
@MainActor
final class Tray {
    private unowned let app: App
    private var visible = false
    private var actions: [Int32: () -> Void] = [:]

    init(app: App) { self.app = app }

    static var isAvailable: Bool { sotto_tray_has_host() }

    func update(visible: Bool, state: DictationState) {
        if visible != self.visible {
            self.visible = visible
            if visible {
                var events = sotto_tray_events()
                events.context = Unmanaged.passUnretained(self).toOpaque()
                events.menu_opening = { context in onMain(context, Tray.self) { $0.buildMenu() } }
                events.item_clicked = { context, id in onMain(context, Tray.self) { $0.actions[id]?() } }
                events.host_changed = { context, _ in onMain(context, Tray.self) { $0.app.trayHostChanged() } }
                sotto_tray_show(&events)
                buildMenu()
            } else {
                sotto_tray_hide()
            }
        }
        if visible { setIcon(state) }
    }

    private func setIcon(_ state: DictationState) {
        let color: ui_color, status: String
        switch state {
        case .recording: (color, status) = (Palette.red, "Listening")
        case .transcribing: (color, status) = (Palette.amberBright, "Transcribing")
        default: (color, status) = (Palette.textPrimary, "Sotto")
        }
        let size = 48
        let image = ui_image_new(Int32(size), Int32(size), 1)
        defer { ui_image_free(image) }
        let cr = ui_image_context(image)!
        for (i, height) in [14.0, 26, 38, 26, 14].enumerated() {
            draw_round_rect(cr, 5.5 + Double(i) * 8.25, (48 - height) / 2, 4, height, 2)
            draw_fill(cr, color)
        }
        var width: Int32 = 0, height: Int32 = 0, stride: Int32 = 0
        let bytes = ui_image_pixels(image, &width, &height, &stride)!
        var pixels = [UInt32](repeating: 0, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                let i = y * Int(stride) + x * 4
                let alpha = UInt32(bytes[i + 3])
                guard alpha > 0 else { continue }
                func full(_ c: UInt8) -> UInt32 { min(255, UInt32(c) * 255 / alpha) }
                pixels[y * size + x] = alpha << 24 | full(bytes[i + 2]) << 16 | full(bytes[i + 1]) << 8 | full(bytes[i])
            }
        }
        sotto_tray_set_icon(pixels, Int32(size), status)
    }

    private func buildMenu() {
        actions = [:]
        var items: [sotto_menu_item] = []
        var labels: [UnsafeMutablePointer<CChar>?] = []
        defer { labels.forEach { free($0) } }
        func add(
            _ label: String?, parent: Int32 = 0, on: Bool? = nil, submenu: Bool = false, _ action: (() -> Void)? = nil
        ) -> Int32 {
            let id = Int32(items.count + 1)
            let text = label.map { strdup($0)! }
            labels.append(text)
            items.append(
                sotto_menu_item(
                    id: id, parent: parent, label: text, radio: on.map { $0 ? 1 : 0 } ?? -1, is_submenu: submenu))
            actions[id] = action
            return id
        }

        let settings = app.core.settings, session = app.core.session
        let hotKey = settings.linuxHotKey.label
        if session.isRecording {
            _ = add("Stop & Insert (\(hotKey))") { [app] in app.toggleFromMenu() }
            _ = add("Cancel Recording (Esc)") { session.cancel() }
        } else {
            _ = add("Dictate (\(hotKey))") { [app] in app.toggleFromMenu() }
        }
        _ = add("Transcribe Audio File…") { [app] in app.chooseAudioFile() }
        _ = add(nil)

        let modes = add("Recording Mode", submenu: true)
        for mode in RecordingMode.allCases {
            _ = add(mode.displayName, parent: modes, on: settings.recordingMode == mode) { [app] in
                app.core.updateSettings { $0.recordingMode = mode }
            }
        }
        let tones = add("Default Tone", submenu: true)
        for tone in StyleTone.allCases {
            _ = add(tone.displayName, parent: tones, on: settings.defaultTone == tone) { [app] in
                app.core.updateSettings { $0.defaultTone = tone }
            }
        }
        let models = add("Speech Model", submenu: true)
        for model in settings.installedAsrModels {
            _ = add(model.displayName, parent: models, on: settings.activeAsrModelId == model.id) { [app] in
                app.core.selectAsrModel(id: model.id)
            }
        }
        _ = add("Live Preview at Cursor", on: settings.liveTranscription) { [app] in
            app.core.updateSettings { $0.liveTranscription.toggle() }
        }
        _ = add(nil)
        _ = add("Settings…") { [app] in app.openSettings() }
        _ = add(nil)
        _ = add("Quit Sotto") { ui_quit() }
        sotto_tray_set_menu(items, Int32(items.count))
    }
}
