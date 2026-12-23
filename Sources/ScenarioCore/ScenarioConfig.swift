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
    /// Opt in to an isolated Mac run: `buildSettings` must give the copy a `PRODUCT_BUNDLE_IDENTIFIER` ending in
    /// `.scenario`, and its saved preferences are deleted before each run. Default (nil or false): the copy keeps the
    /// app's own bundle id, signing and entitlements, so push, iCloud and the app's backend keep working. It then shares
    /// preferences with an installed copy of the app. Mac only: an iOS app runs in the simulator and is never isolated this way.
    public var sandboxed: Bool?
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
