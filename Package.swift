// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ClipDeck",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "AppStorage", path: "Sources/AppStorage"),
        .target(name: "AppCore", dependencies: ["AppStorage"], path: "Sources/AppCore"),
        .target(name: "AppUI", dependencies: ["AppCore", "AppStorage"], path: "Sources/AppUI"),
        .executableTarget(
            name: "ClipDeckChecks",
            dependencies: ["AppUI", "AppStorage", "AppCore"],
            path: "Tests/ClipDeckChecks"
        ),
        .executableTarget(
            name: "ClipDeck",
            dependencies: ["AppUI", "AppCore", "AppStorage"],
            path: "Sources/ClipDeck"
        ),
    ]
)
