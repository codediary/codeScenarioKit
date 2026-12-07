// swift-tools-version: 6.0
import PackageDescription

/// Runs JSON UI scenarios against an app with XCUITest. Knows no app: each app brings its own
/// scenarios, accessibility ids and (later) seed handlers. See the "Automation using XCUI Testing"
/// outline.
///
/// - ScenarioCore: scenario model, variables, validation. Foundation only.
/// - ScenarioReport: `steps.json` models. Foundation only.
/// - ScenarioRunner: the XCTest runner; link it into a UI test target only, never into the app.
/// - ui-scenario: the command line that builds an app copy and runs a scenario against it.
let package = Package(
    name: "codeScenarioKit",
    platforms: [.macOS(.v15), .iOS(.v17)],
    products: [
        .library(name: "ScenarioCore", targets: ["ScenarioCore"]),
        .library(name: "ScenarioReport", targets: ["ScenarioReport"]),
        .library(name: "ScenarioRunner", targets: ["ScenarioRunner"]),
        .library(name: "ScenarioHooks", targets: ["ScenarioHooks"]),
        .executable(name: "ui-scenario", targets: ["ui-scenario"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        .target(name: "ScenarioCore"),
        .target(name: "ScenarioReport"),
        .target(name: "ScenarioRunner", dependencies: ["ScenarioCore", "ScenarioReport"]),
        .target(name: "ScenarioHooks", dependencies: ["ScenarioCore"]),
        .executableTarget(
            name: "ui-scenario",
            dependencies: [
                "ScenarioCore", "ScenarioReport",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(name: "ScenarioCoreTests", dependencies: ["ScenarioCore"]),
        .testTarget(name: "ScenarioRunnerTests", dependencies: ["ScenarioRunner", "ScenarioCore"]),
        .testTarget(name: "ScenarioHooksTests", dependencies: ["ScenarioHooks", "ScenarioRunner", "ScenarioCore"]),
    ],
    swiftLanguageModes: [.v5]
)
