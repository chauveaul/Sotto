// swift-tools-version:5.10
// Sotto for Linux: private, fully local dictation for niri and Hyprland.
//
// Build it with Nix, from the repository root:
//   nix build            the app
//   nix develop          a shell where `swift build` works in this folder
// The logic shared with the macOS app, and its tests, are in ../../shared.
import Foundation
import PackageDescription

/// Flags from pkg-config, which the Nix shell sets up. Not SwiftPM's own
/// `pkgConfig:` support, because that rejects some of GTK's flags.
func pkgConfig(_ mode: String, _ packages: [String]) -> [String] {
    // By hand, because the Nix sandbox has no /usr/bin/env.
    let folders = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
    guard let tool = folders.map({ "\($0)/pkg-config" }).first(where: FileManager.default.isExecutableFile) else {
        fatalError("pkg-config not found. Build with `nix build`, or inside `nix develop`.")
    }
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = [mode] + packages
    process.standardOutput = output
    do { try process.run() } catch { fatalError("pkg-config: \(error)") }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { fatalError("Missing one of: \(packages.joined(separator: ", "))") }
    return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init)
}

func cTarget(_ name: String, _ packages: [String], excluding: [String] = []) -> Target {
    .target(
        name: name, path: "Sources/\(name)", exclude: excluding, publicHeadersPath: "include",
        cSettings: [.unsafeFlags(["-Wno-unused-parameter"] + pkgConfig("--cflags", packages))],
        linkerSettings: [.unsafeFlags(pkgConfig("--libs", packages))])
}

let package = Package(
    name: "SottoLinux",
    dependencies: [.package(name: "SottoShared", path: "../../shared")],
    targets: [
        // Overlay windows, settings window and drawing. Listed first on purpose:
        // gtk4-layer-shell must be linked ahead of libwayland-client.
        cTarget("CSottoUI", ["gtk4-layer-shell-0", "libadwaita-1"]),
        // Text input, clipboard, hotkeys and focused app, from the compositor.
        cTarget("CSottoWayland", ["wayland-client", "xkbcommon"], excluding: ["protocols/generate.sh"]),
        // Microphone and sound cues.
        cTarget("CSottoAudio", ["libpipewire-0.3"]),
        // Tray icon, niri key grabs, accessibility and links, over D-Bus.
        cTarget("CSottoDesktop", ["gio-unix-2.0", "atspi-2"]),
        .executableTarget(
            name: "sotto",
            dependencies: [
                "CSottoUI", "CSottoWayland", "CSottoAudio", "CSottoDesktop",
                .product(name: "SottoCore", package: "SottoShared"),
                .product(name: "SottoEngine", package: "SottoShared"),
            ],
            path: "Sources/Sotto"),
    ]
)
