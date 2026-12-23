// swift-tools-version: 6.2
import PackageDescription

var targets: [Target] = [
    // Everything that doesn't need a Mac: transcript assembly, speaker separation,
    // echo removal, storage. Kept separate so it can be unit-tested anywhere.
    .target(name: "NotesCore", swiftSettings: [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))]),
    .testTarget(name: "NotesCoreTests", dependencies: ["NotesCore"]),
]
#if os(macOS)
targets.append(.executableTarget(name: "LocalNoteTaker", dependencies: ["NotesCore"]))
#endif

let package = Package(
    name: "LocalNoteTaker",
    platforms: [.macOS("26.0")],
    targets: targets,
    swiftLanguageModes: [.v5]
)
