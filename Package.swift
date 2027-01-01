// swift-tools-version: 5.9
import PackageDescription

// This is the only line that names the module apps import.
let name = "StoryTray"

let package = Package(
    name: name,
    platforms: [.iOS(.v15)],
    products: [.library(name: name, targets: [name])],
    targets: [
        .target(name: name, path: "Sources/Player", resources: [.copy("PrivacyInfo.xcprivacy")]),
        .testTarget(name: "PlayerTests", dependencies: [.target(name: name)], path: "Tests/PlayerTests"),
    ]
)
