import Foundation
import ServiceManagement
import SottoEngine

/// Start at login, through macOS's own login item list.
@MainActor
enum LoginItem {
    private static var isAppBundle: Bool { Bundle.main.bundlePath.hasSuffix(".app") }

    static func apply(_ enabled: Bool) {
        guard isAppBundle else { return }
        // macOS may refuse this for unsigned builds; the setting is then simply not honoured.
        if enabled {
            try? SMAppService.mainApp.register()
        } else {
            try? SMAppService.mainApp.unregister()
        }
    }

    /// Reflects a login item enabled outside Sotto in the setting.
    static func syncFromSystem(_ core: AppCore) {
        guard isAppBundle, SMAppService.mainApp.status == .enabled, !core.settings.launchAtLogin else { return }
        core.updateSettings { $0.launchAtLogin = true }
    }
}
