// swift-tools-version: 6.0
// The Mac app (v0.2). `MusicOrganizerKit` holds everything that can be tested without a
// window: the engine connection, the library's shape, the play queue, the lyrics parser.
// `MusicOrganizer` is the SwiftUI app. Build the double-clickable app with
// scripts/build_app.sh. The app's one package from elsewhere is MPVKit (libmpv), which plays
// films and video files.
import PackageDescription

let settings: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "MusicOrganizer",
    platforms: [.macOS(.v14)],
    dependencies: [
        // libmpv, the player for films and for any video file (the owner's yes, 2026-10-07).
        // MPVKit is mpv built as a Swift package; the `MPVKit` product is its LGPL build
        // (never `MPVKit-GPL`). Pinned to one version, so a change over there never arrives by itself.
        .package(url: "https://github.com/mpvkit/MPVKit.git", exact: "1.0.0"),
    ],
    targets: [
        .target(name: "MusicOrganizerKit", swiftSettings: settings),
        // The one view a film is drawn in, over OpenGL (mpv's own way of drawing inside
        // an app). Apple marks all of OpenGL deprecated, so this target alone is built
        // with warnings off; nothing else belongs in it.
        .target(
            name: "FilmDrawing",
            dependencies: [.product(name: "MPVKit", package: "MPVKit")],
            swiftSettings: settings + [.unsafeFlags(["-suppress-warnings"])]),
        .executableTarget(
            name: "MusicOrganizer",
            dependencies: [
                "MusicOrganizerKit",
                "FilmDrawing",
                .product(name: "MPVKit", package: "MPVKit"),
            ],
            swiftSettings: settings),
        .testTarget(
            name: "MusicOrganizerKitTests", dependencies: ["MusicOrganizerKit"],
            swiftSettings: settings),
    ]
)
