// swift-tools-version:5.9
import PackageDescription

// UnafkKit is everything an Apple client needs that does not depend on AppKit:
// the connection, the decoder, sound, and the measurements. unafk-mac is the
// Mac app and command line bench on top of it.
let package = Package(
    name: "unafk-apple",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "UnafkKit", targets: ["UnafkKit"]),
        .executable(name: "unafk-mac", targets: ["unafk-mac"]),
    ],
    targets: [
        .target(name: "UnafkKit"),
        .executableTarget(name: "unafk-mac", dependencies: ["UnafkKit"]),
    ]
)
