// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CodexLimits",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "CodexLimits", targets: ["CodexLimits"])],
    targets: [
        .target(name: "LimitsCore"),
        .executableTarget(name: "CodexLimits", dependencies: ["LimitsCore"], resources: [.copy("Resources/OpenAIMark.svg")]),
        .testTarget(name: "LimitsCoreTests", dependencies: ["LimitsCore"], resources: [.copy("Fixtures")])
    ]
)
