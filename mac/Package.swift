// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "IRelay",
    platforms: [.macOS(.v13)],
    targets: [
        // The file logic, kept apart from the UI so it can be tested.
        .target(name: "RelayCore", path: "Sources/RelayCore"),
        .executableTarget(name: "IRelay", dependencies: ["RelayCore"], path: "Sources/IRelay"),
        // `swift run RelayCoreChecks`: a plain program, so it runs with only the Command Line Tools
        // (no XCTest, no Swift Testing macros).
        .executableTarget(name: "RelayCoreChecks", dependencies: ["RelayCore"], path: "Checks"),
    ],
    // Swift 5 language mode: Swift 6's strict concurrency checks are not adopted yet.
    swiftLanguageModes: [.v5]
)
