// swift-tools-version:5.10
// Code shared by the macOS and Linux apps, so both behave the same way.
//
//   SottoCore     Pure logic: cleanup, settings, catalog, dictation state machine.
//   SottoEngine   Speech recognition, local LLM and model files on top of it.
//   CSottoSherpa  A thin C facade over the sherpa-onnx C API.
import Foundation
import PackageDescription

let sharedDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

// Where sherpa-onnx lives: SOTTO_SHERPA_PREFIX (set by the Nix build), or the
// copy fetched by scripts/fetch-macos-deps.sh.
let sherpaPrefix =
    Context.environment["SOTTO_SHERPA_PREFIX"]
    ?? sharedDir.deletingLastPathComponent().appendingPathComponent("macos/Sotto/Vendor/sherpa-onnx").path

let package = Package(
    name: "SottoShared",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SottoCore", targets: ["SottoCore"]),
        .library(name: "SottoEngine", targets: ["SottoEngine"]),
    ],
    targets: [
        .target(name: "SottoCore"),
        .target(
            name: "CSottoSherpa",
            cSettings: [.unsafeFlags(["-I\(sherpaPrefix)/include"])],
            linkerSettings: [
                .linkedLibrary("sherpa-onnx-c-api"),
                .unsafeFlags(["-L\(sherpaPrefix)/lib"]),
            ]
        ),
        .target(name: "SottoEngine", dependencies: ["SottoCore", "CSottoSherpa"]),
        .testTarget(name: "SottoCoreTests", dependencies: ["SottoCore"]),
        // Runs the real models. Skipped unless SOTTO_MODELS_DIR and SOTTO_TEST_WAV are set.
        .testTarget(
            name: "SottoEngineTests",
            dependencies: ["SottoEngine"],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "\(sherpaPrefix)/lib"])]
        ),
    ]
)
