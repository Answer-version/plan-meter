// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PlanMeter",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .executable(name: "PlanMeter", targets: ["PlanMeter"]),
    ],
    targets: [
        .target(
            name: "PlanMeterCore",
            path: "Sources/PlanMeterCore"
        ),
        .executableTarget(
            name: "PlanMeter",
            dependencies: ["PlanMeterCore"],
            path: "Sources/PlanMeter"
        ),
        .testTarget(
            name: "PlanMeterCoreTests",
            dependencies: ["PlanMeterCore"],
            path: "Tests/PlanMeterCoreTests"
        ),
    ]
)
