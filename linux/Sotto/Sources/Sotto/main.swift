import CSottoUI
import Foundation
import SottoCore

let appID = "dev.chauveau.sotto"

let usage = """
    Usage: sotto [COMMAND]

    Without a command, starts Sotto, or opens Settings if it is already running.

      toggle              start dictating, or stop and insert
      start, stop         the same, one at a time (bind these to press and release)
      cancel              stop without inserting
      undo                take back the last dictation
      settings            open the Settings window
      transcribe FILE     transcribe an audio file and copy the text
      status              print what Sotto can use on this desktop
      quit                quit

    """

/// Checks the arguments here, so a mistake is reported in the terminal it was typed in.
@MainActor
func run() -> Int32 {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch Command(arguments: arguments, directory: FileManager.default.currentDirectoryPath) {
    case .none where arguments.first == "--help" || arguments.first == "-h":
        print(usage, terminator: "")
        return 0
    case .none:
        FileHandle.standardError.write(Data("sotto: unknown command\n\n\(usage)".utf8))
        return 2
    case .version:
        print("sotto \(ProcessInfo.processInfo.environment["SOTTO_VERSION"] ?? "development build")")
        return 0
    case .launch, .settings, .transcribe:
        break
    case .toggle, .start, .stop, .cancel, .undo, .status, .quit:
        guard ui_is_running(appID) else {
            FileHandle.standardError.write(Data("sotto: not running. Start it with: sotto\n".utf8))
            return 1
        }
    }

    let app = App()
    var events = ui_app_events()
    events.context = Unmanaged.passUnretained(app).toOpaque()
    events.startup = { context in onMain(context, App.self) { $0.start() } }
    events.command = { context, argc, argv, directory in
        let words = (1..<max(1, Int(argc))).compactMap { i in argv?[i].map { String(cString: $0) } }
        let directory = directory.map { String(cString: $0) } ?? "/"
        return onMain(context, App.self) { app in
            guard let command = Command(arguments: words, directory: directory) else { return nil }
            return app.perform(command).flatMap { strdup($0) }
        }
    }
    events.shutdown = { context in onMain(context, App.self) { $0.shutdown() } }
    return withExtendedLifetime(app) {
        ui_run(appID, CommandLine.argc, CommandLine.unsafeArgv, &events)
    }
}

// Top-level code runs on the main thread.
exit(MainActor.assumeIsolated { run() })
