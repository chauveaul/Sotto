import Foundation
import SottoEngine

/// Start at login, through a systemd user service.
@MainActor
enum LoginItem {
    static let unit = "sotto.service"

    private static var unitFile: URL {
        configHome.appendingPathComponent("systemd/user/\(unit)")
    }
    private static var configHome: URL {
        if let dir = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], dir.hasPrefix("/") {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config", isDirectory: true)
    }

    /// True when the NixOS or Home Manager module installed the service, so only
    /// that configuration can change it.
    static var isManaged: Bool {
        guard let path = property("FragmentPath"), !path.isEmpty else { return false }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return real.hasPrefix("/nix/store/") || real.hasPrefix("/etc/") || real.hasPrefix("/usr/")
    }

    static var isEnabled: Bool {
        guard let state = property("UnitFileState") else { return false }
        // Home Manager and NixOS link the service into the target themselves.
        return state.hasPrefix("enabled") || state == "linked" || state == "static" || isManaged
    }

    /// Returns a message when it didn't work.
    static func apply(_ enabled: Bool) -> String? {
        guard !isManaged else { return "Your NixOS configuration decides this" }
        do {
            if enabled {
                try FileManager.default.createDirectory(
                    at: unitFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try contents.write(to: unitFile, atomically: true, encoding: .utf8)
                guard systemctl(["daemon-reload"]) != nil, systemctl(["enable", unit]) != nil else {
                    return "systemd didn't accept the login service"
                }
            } else if FileManager.default.fileExists(atPath: unitFile.path) {
                // Doesn't stop Sotto now, even when it was started by this service.
                _ = systemctl(["disable", unit])
                try FileManager.default.removeItem(at: unitFile)
                _ = systemctl(["daemon-reload"])
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func syncFromSystem(_ core: AppCore) {
        let enabled = isEnabled
        if core.settings.launchAtLogin != enabled { core.updateSettings { $0.launchAtLogin = enabled } }
    }

    private static var contents: String {
        """
        # Written by Sotto. Turn it off in Settings.
        [Unit]
        Description=Sotto dictation
        PartOf=graphical-session.target
        After=graphical-session.target

        [Service]
        ExecStart="\(executable)" --background
        Restart=on-failure
        # How GTK exits when the compositor goes away, i.e. at logout. Crashes still restart.
        SuccessExitStatus=1
        # Sotto never uses the network; this makes the system enforce it.
        RestrictAddressFamilies=AF_UNIX
        LockPersonality=yes
        NoNewPrivileges=yes

        [Install]
        WantedBy=graphical-session.target

        """
    }

    /// The path on PATH if there is one: unlike a store path, it survives updates.
    private static var executable: String {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for directory in path.split(separator: ":") where !directory.hasPrefix("/nix/store/") {
            let candidate = "\(directory)/sotto"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return ProcessInfo.processInfo.environment["SOTTO_EXECUTABLE"]
            ?? (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")) ?? "sotto"
    }

    private static func property(_ name: String) -> String? {
        systemctl(["show", unit, "--property", name, "--value"])
    }

    private static func systemctl(_ arguments: [String]) -> String? {
        guard let tool = Executable("systemctl") ?? Executable("/run/current-system/sw/bin/systemctl"),
            let (status, data) = try? tool.run(["--user"] + arguments), status == 0
        else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
