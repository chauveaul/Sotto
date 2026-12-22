// swift-tools-version:5.10
// Sotto for macOS: private, fully local dictation that lives in the notch.
//
// Fetch the native libraries and the bundled model first:
//   scripts/fetch-macos-deps.sh        (from the repository root)
// then build the app with macos/Sotto/build-app.sh.
import Foundation
import PackageDescription

// The sherpa-onnx dylibs are fetched into Vendor/ by scripts/fetch-macos-deps.sh.
// Absolute paths because the linker does not run from the package directory.
let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let sherpaLib = "\(packageDir)/Vendor/sherpa-onnx/lib"
let llamaLib = "\(packageDir)/Vendor/llama/lib"

let package = Package(
    name: "Sotto",
    platforms: [.macOS(.v14)],
    targets: [
        // The app: notch panel, menu bar, settings, hotkey, microphone, recognizer, LLM and text insertion.
        .executableTarget(
            name: "Sotto",
            dependencies: ["SottoCore", "CSottoSherpa"],
            path: "Sources/Sotto",
            linkerSettings: [
                // Inside Sotto.app the dylibs sit in Contents/Frameworks; for
                // `swift run` they are found in Vendor/ directly.
                .unsafeFlags([
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", sherpaLib,
                    "-Xlinker", "-rpath", "-Xlinker", llamaLib,
                ])
            ]
        ),
        // A thin C facade over the sherpa-onnx C API (recognizer + Silero VAD).
        .target(
            name: "CSottoSherpa",
            path: "Sources/CSottoSherpa",
            cSettings: [
                .headerSearchPath("../../Vendor/sherpa-onnx/include")
            ],
            linkerSettings: [
                .linkedLibrary("sherpa-onnx-c-api"),
                .unsafeFlags(["-L", sherpaLib]),
            ]
        ),
        // Pure logic with no AppKit, shared shape with the Android app:
        // transcript cleanup, chunking and the waveform meter.
        .target(
            name: "SottoCore",
            path: "Sources/SottoCore"
        ),
        .testTarget(
            name: "SottoCoreTests",
            dependencies: ["SottoCore"],
            path: "Tests/SottoCoreTests"
        ),
    ]
)
