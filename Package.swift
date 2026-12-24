// swift-tools-version: 6.1
import PackageDescription

var targets: [Target] = [
    // Everything that doesn't need a Mac: transcript assembly, speaker separation,
    // echo removal, storage. Kept separate so it can be unit-tested anywhere.
    .target(name: "NotesCore", swiftSettings: [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))]),
    .testTarget(name: "NotesCoreTests", dependencies: ["NotesCore"]),
]
#if os(macOS)
targets += [
    // transcribe.cpp, which runs the speech models. Only Engine.swift knows about it.
    .binaryTarget(name: "CTranscribe", url: "https://github.com/handy-computer/transcribe.cpp/releases/download/v0.6.0/TranscribeCpp.xcframework.zip",
                  checksum: "f28118bb9223a5165319fff039af5ba0c8d645b55840ea9644c7d9ca88363ccd"),
    .executableTarget(name: "LocalNoteTaker", dependencies: ["NotesCore", "CTranscribe"],
                      linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
]
#endif

let package = Package(
    name: "LocalNoteTaker",
    platforms: [.macOS(.v15)],
    targets: targets,
    swiftLanguageModes: [.v5]
)
