// swift-tools-version: 6.2
import Foundation
import PackageDescription

// Embedded so macOS shows a microphone prompt with a reason string for the CLI binary.
let infoPlist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Support/Info.plist").path

// What WebRTC's own build defines on macOS. Without NDEBUG its debug checks are on, and a failed one ends the process.
let webrtcDefines = [("WEBRTC_POSIX", "1"), ("WEBRTC_MAC", "1"), ("WEBRTC_APM_DEBUG_DUMP", "0")]
// Debug builds optimize it too: otherwise its tests take so much CPU that tests which wait for a moment miss it.
let webrtcFlags: [CSetting] = [
    .disableWarning("shorten-64-to-32"), .define("NDEBUG", .when(configuration: .release)),
    .unsafeFlags(["-O2"], .when(configuration: .debug)),
]
let webrtcCxxFlags: [CXXSetting] = [
    .disableWarning("shorten-64-to-32"), .define("NDEBUG", .when(configuration: .release)),
    .unsafeFlags(["-O2"], .when(configuration: .debug)),
]
let webrtcRoots = ["upstream/webrtc-audio-processing/webrtc", "upstream/abseil-cpp"]

let package = Package(
    name: "meetcap",
    platforms: [.macOS("14.4")],
    dependencies: [
        // ASR/VAD + diarization only; drops TTS and the NeMo text-normalization engine.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: ["Diarizer"]),
        // Renders the summaries in the menu bar app.
        .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0"),
    ],
    targets: [
        // WebRTC's echo canceller behind a small C interface. See upstream/README.md in it.
        .target(
            name: "CEchoCanceller",
            exclude: [
                "upstream/MANIFEST",
                "upstream/README.md",
                "upstream/abseil-cpp/AUTHORS",
                "upstream/abseil-cpp/LICENSE",
                "upstream/webrtc-audio-processing/AUTHORS",
                "upstream/webrtc-audio-processing/COPYING",
                "upstream/webrtc-audio-processing/webrtc/LICENSE",
                "upstream/webrtc-audio-processing/webrtc/PATENTS",
                "upstream/webrtc-audio-processing/webrtc/common_audio/third_party/ooura/LICENSE",
                "upstream/webrtc-audio-processing/webrtc/common_audio/third_party/spl_sqrt_floor/LICENSE",
            ],
            cSettings: webrtcDefines.map { .define($0.0, to: $0.1) } + webrtcRoots.map { .headerSearchPath($0) }
                + webrtcFlags,
            cxxSettings: webrtcDefines.map { .define($0.0, to: $0.1) } + webrtcRoots.map { .headerSearchPath($0) }
                + webrtcCxxFlags
        ),
        // What the call apps are doing, for both programs.
        .target(name: "Calls"),
        .executableTarget(
            name: "meetcap",
            dependencies: ["CEchoCanceller", "Calls", .product(name: "FluidAudio", package: "FluidAudio")],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker", infoPlist]),
            ]
        ),
        // The menu bar app with the recent summaries.
        .executableTarget(name: "meetingsmenu", dependencies: ["Calls", .product(name: "Markdown", package: "swift-markdown")]),
        .testTarget(name: "CallsTests", dependencies: ["Calls"]),
        .testTarget(name: "meetingsmenuTests", dependencies: ["meetingsmenu"]),
        .testTarget(name: "meetcapTests", dependencies: ["meetcap"]),
    ],
    cxxLanguageStandard: .cxx17
)
