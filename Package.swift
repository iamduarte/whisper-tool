// swift-tools-version: 5.10
//
// Whisper Tool — local push-to-talk dictation for macOS.
//
// Layout:
//   CWhisper        C bridge to the vendored whisper.cpp (static libs built by
//                   scripts/build-whisper.sh into .whisper/<platform>/lib).
//   WhisperCore     All platform-independent logic: dictation state machine,
//                   settings, model catalog/download, audio resampling,
//                   model lifecycle, whisper.cpp wrapper. Builds and is
//                   unit-tested on Linux as well as macOS.
//   SpeechEngines   The engines a build can run: Whisper everywhere, plus
//                   NVIDIA Parakeet through FluidAudio (Core ML) on macOS.
//   WhisperTool     The macOS menu-bar app (AppKit/SwiftUI/AVFoundation).
//                   Compiles to a stub on non-macOS platforms.
//   wt-bench        CLI that transcribes a WAV file with a given model and
//                   prints timings, or compares models over saved recordings
//                   (--compare, with word error rate).

import PackageDescription
import Foundation

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path

#if os(macOS)
let whisperPlatform = "macos"
#else
let whisperPlatform = "linux"
#endif

let whisperLibDir = "\(packageRoot)/.whisper/\(whisperPlatform)/lib"

let package = Package(
    name: "WhisperTool",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "WhisperTool", targets: ["WhisperTool"]),
        .executable(name: "wt-bench", targets: ["wt-bench"]),
    ],
    dependencies: [
        // Parakeet on Core ML / the Neural Engine. macOS only (see SpeechEngines).
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.5"),
    ],
    targets: [
        .target(
            name: "CWhisper",
            path: "Sources/CWhisper",
            linkerSettings: [
                .unsafeFlags(["-L\(whisperLibDir)"]),
                // Order matters for GNU ld with static archives: dependents first.
                .linkedLibrary("whisper"),
                .linkedLibrary("ggml"),
                .linkedLibrary("ggml-metal", .when(platforms: [.macOS])),
                .linkedLibrary("ggml-blas", .when(platforms: [.macOS])),
                .linkedLibrary("ggml-cpu"),
                .linkedLibrary("ggml-base"),
                .linkedFramework("Foundation", .when(platforms: [.macOS])),
                .linkedFramework("Metal", .when(platforms: [.macOS])),
                .linkedFramework("MetalKit", .when(platforms: [.macOS])),
                .linkedFramework("Accelerate", .when(platforms: [.macOS])),
                .linkedLibrary("c++", .when(platforms: [.macOS])),
                .linkedLibrary("stdc++", .when(platforms: [.linux])),
                .linkedLibrary("m", .when(platforms: [.linux])),
                .linkedLibrary("pthread", .when(platforms: [.linux])),
            ]
        ),
        .target(
            name: "WhisperCore",
            dependencies: ["CWhisper"]
        ),
        .target(
            name: "SpeechEngines",
            dependencies: [
                "WhisperCore",
                .product(name: "FluidAudio", package: "FluidAudio", condition: .when(platforms: [.macOS])),
            ]
        ),
        .executableTarget(
            name: "WhisperTool",
            dependencies: ["WhisperCore", "SpeechEngines"]
        ),
        .executableTarget(
            name: "wt-bench",
            dependencies: ["WhisperCore", "SpeechEngines"]
        ),
        .testTarget(
            name: "WhisperCoreTests",
            dependencies: ["WhisperCore"]
        ),
    ]
)
