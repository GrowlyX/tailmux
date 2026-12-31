// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "TailmuxBar",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1")
    ],
    targets: [
        .executableTarget(
            name: "TailmuxBar",
            dependencies: ["Sparkle"],
            path: "Sources/TailmuxBar",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])])
    ]
)
