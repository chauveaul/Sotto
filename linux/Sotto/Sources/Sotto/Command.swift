import Foundation

/// What `sotto …` can ask of the running app.
enum Command: Equatable {
    case launch(background: Bool)
    case toggle, start, stop, cancel, undo, settings, status, version, quit
    case transcribe(URL)

    init?(arguments: [String], directory: String) {
        func file(_ path: String) -> URL? {
            if path.hasPrefix("file://") { return URL(string: path) }
            return URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: directory, isDirectory: true))
        }
        switch (arguments.first, arguments.count) {
        case (nil, _): self = .launch(background: false)
        // Used by the login service: starting twice must not pop up Settings.
        case ("--background", 1): self = .launch(background: true)
        case ("toggle", 1): self = .toggle
        case ("start", 1): self = .start
        case ("stop", 1): self = .stop
        case ("cancel", 1): self = .cancel
        case ("undo", 1): self = .undo
        case ("settings", 1): self = .settings
        case ("status", 1): self = .status
        case ("quit", 1): self = .quit
        case ("--version", 1): self = .version
        case ("transcribe", 2):
            guard let url = file(arguments[1]) else { return nil }
            self = .transcribe(url)
        case (let path?, 1) where !path.hasPrefix("-"):
            // "Open With" passes the file alone.
            guard let url = file(path), FileManager.default.fileExists(atPath: url.path) else { return nil }
            self = .transcribe(url)
        default: return nil
        }
    }
}
