// swift-tools-version:5.10
// Sotto for macOS: private, fully local dictation that lives at the screen edge.
//
// Fetch the native libraries and the bundled model first:
//   scripts/fetch-macos-deps.sh        (from the repository root)
// then build the app with macos/Sotto/build-app.sh. The logic shared with the
// Linux app, and its tests, are in ../../shared.
import Foundation
import PackageDescription

// The dylibs are fetched into Vendor/ by scripts/fetch-macos-deps.sh.
// Absolute paths because the linker does not run from the package directory.
let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let sherpaLib = "\(packageDir)/Vendor/sherpa-onnx/lib"
let llamaLib = "\(packageDir)/Vendor/llama/lib"

let package = Package(
    name: "Sotto",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "SottoShared", path: "../../shared")],
    targets: [
        // The app: panel, menu bar, settings, hotkey, microphone and text insertion.
        .executableTarget(
            name: "Sotto",
            dependencies: [
                .product(name: "SottoCore", package: "SottoShared"),
                .product(name: "SottoEngine", package: "SottoShared"),
            ],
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
        )
    ]
)
