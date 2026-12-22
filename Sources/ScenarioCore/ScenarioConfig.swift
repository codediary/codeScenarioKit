import Foundation

/// What an app tells the CLI, in `codeScenarios/config.json` at its repo root. The package knows
/// nothing else about the app.
public struct ScenarioConfig: Codable, Equatable, Sendable {
    public var scheme: String
    /// The UI test target that holds the `ScenarioTestCase` subclass.
    public var uiTestTarget: String
    /// `macos` or `ios`.
    public var platform: String
    /// The `.xcodeproj` to build; default: the only one in the repo root.
    public var project: String?
    /// The `.xcworkspace` to build with, so its locked package versions are used. Default: build `project`.
    public var workspace: String?
    /// xcodebuild destination when `--destination` is not given, e.g. `platform=iOS Simulator,name=iPhone Duo`.
    /// Default for `macos`: `platform=macOS`.
    public var destination: String?
    /// Passed to xcodebuild as `NAME=value` for the scenario build only, e.g. another bundle id, so the
    /// copy under test can't be mixed up with an app of the same id that is already running.
    public var buildSettings: [String: String]?
    /// The custom actions the app registers with ScenarioHooks. Optional: without it `validate` does not check custom
    /// step names or args; with it, it rejects an unknown name and wrong args, and `ui-scenario actions` lists them.
    public var customActions: [CustomActionSpec]?

    public static func load(from url: URL) throws -> ScenarioConfig {
        try JSONDecoder().decode(ScenarioConfig.self, from: Data(contentsOf: url))
    }
}
