// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SoundScroller",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SoundScroller", targets: ["SoundScroller"])],
    targets: [
        .executableTarget(name: "SoundScroller", path: "Sources/SoundScroller"),
        .testTarget(name: "SoundScrollerTests", dependencies: ["SoundScroller"], path: "Tests/SoundScrollerTests")
    ]
)
