// swift-tools-version: 6.0
// TSESCore — shared code for TSE-S IPTV (tvOS), TSE-S Dock (macOS) and, later, iOS.
// Licensed under the PolyForm Noncommercial License 1.0.0 (see LICENSE).

import PackageDescription

let package = Package(
    name: "TSESCore",
    platforms: [
        .tvOS(.v17),
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "XtreamKit", targets: ["XtreamKit"]),
        .library(name: "CatalogStore", targets: ["CatalogStore"]),
        .library(name: "PlayerKit", targets: ["PlayerKit"]),
        // Optional: the FFmpeg engine (MPVKit, LGPL). Linked by the full build, left out of the App Store build.
        .library(name: "FFmpegEngine", targets: ["FFmpegEngine"]),
        .library(name: "RecordKit", targets: ["RecordKit"]),
        // .ts → .mp4 without re-encoding (FFmpeg's libavformat). Used by the full TV build and TSE-S Dock.
        .library(name: "MediaRemux", targets: ["MediaRemux"]),
        .library(name: "ShareKit", targets: ["ShareKit"]),
    ],
    dependencies: [
        // MPVKit (libmpv + FFmpeg) powers the optional FFmpegEngine module: raw MPEG-TS, MPEG-2, VP9, AV1, DTS…
        // Use the LGPL "MPVKit" product only, never "MPVKit-GPL" (the GPL is incompatible with this project's noncommercial licence).
        .package(url: "https://github.com/mpvkit/MPVKit.git", exact: "1.0.0"),
    ],
    targets: [
        .target(name: "XtreamKit"),
        .target(name: "CatalogStore", dependencies: ["XtreamKit"]),
        .target(name: "PlayerKit", dependencies: ["XtreamKit"]),
        .target(
            name: "FFmpegEngine",
            dependencies: [
                "PlayerKit",
                "MediaRemux",
                // Apple TV (and later iPhone/iPad) only: the Mac app doesn't play video.
                .product(name: "MPVKit", package: "MPVKit", condition: .when(platforms: [.tvOS, .iOS])),
            ]
        ),
        .target(
            name: "MediaRemux",
            dependencies: [
                "RecordKit",
                // Static FFmpeg libraries: only the demuxing and muxing code this module calls is linked in.
                .product(name: "MPVKit", package: "MPVKit"),
            ]
        ),
        .target(name: "RecordKit", dependencies: ["XtreamKit"]),
        .target(
            name: "ShareKit",
            dependencies: ["RecordKit"],
            resources: [.copy("Resources/index.html")]
        ),
        .testTarget(
            name: "TSESCoreTests",
            dependencies: ["XtreamKit", "CatalogStore", "PlayerKit", "RecordKit", "ShareKit", "MediaRemux"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
