import Foundation

/// One scenario file: a named list of steps run against a freshly launched app.
public struct Scenario: Codable, Equatable, Sendable {
    public static let supportedSchemaVersion = 1

    public var schemaVersion: Int
    public var name: String
    public var description: String?
    public var tags: [String]?
    /// `macos` and/or `ios`; nil = every platform.
    public var platforms: [String]?
    public var vars: [String: String]?
    /// Environment variables the steps read with `${ENV:NAME}`. The run stops before building when one is not set, and
    /// a host app can list them so they can be filled in.
    public var requiresEnv: [String]?
    /// iOS: the bundle id of another installed app to launch and drive instead of the app under test, e.g.
    /// `com.apple.Preferences` for Settings. For set-up a scenario cannot do inside the app. Custom steps cannot
    /// reach such an app.
    public var bundleId: String?
    public var steps: [Step]

    public init(
        schemaVersion: Int = Scenario.supportedSchemaVersion, name: String, description: String? = nil,
        tags: [String]? = nil, platforms: [String]? = nil, vars: [String: String]? = nil, requiresEnv: [String]? = nil, bundleId: String? = nil, steps: [Step]
    ) {
        self.schemaVersion = schemaVersion
        self.name = name
        self.description = description
        self.tags = tags
        self.platforms = platforms
        self.vars = vars
        self.requiresEnv = requiresEnv
        self.bundleId = bundleId
        self.steps = steps
    }

    /// Reads the file and expands its `include` steps (fragments are looked up beside its `codeScenarios` folder).
    public static func load(from url: URL) throws -> Scenario {
        let scenario = try JSONDecoder().decode(Scenario.self, from: Data(contentsOf: url))
        guard scenario.steps.contains(where: { $0.action == .include }) else { return scenario }
        return try scenario.expandingIncludes(fragmentsDirectory: fragmentsDirectory(for: url))
    }

    public static func load(json: String) throws -> Scenario {
        try JSONDecoder().decode(Scenario.self, from: Data(json.utf8))
    }
}

public struct Step: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case tap, type, paste, wait, key
        /// Opens the element's context menu: a 1 s press on iOS, a right-click on macOS.
        case longPress
        /// Swipes up (macOS: scrolls down) until the selected element is on screen and can be tapped, at most 15 times. A lazy list
        /// creates a row only once it is on screen, so a `tap` on a row further down needs this step first.
        case scrollTo
        /// iOS: taps the system back button (id `BackButton`) until the selected element is on screen (at most 6 times), so a scenario starts from a known screen however the app restored its last one.
        case back
        /// An action the app itself defines (`name`, `args`, optional `expect`); it reaches the app, not an element.
        case custom
        /// Does nothing for `seconds`: no selector, and the screen is not read meanwhile. For a wait that no element marks the end of.
        case pause
        /// Scrolls (macOS) or swipes (iOS) `direction` (`up`, `down`, `left`, `right`: `down` shows what is further down) inside the selected element, or the
        /// whole app without a selector. For a list that has to move a fixed way, where `scrollTo` looks for one element.
        case scroll
        /// Quits the app and starts it again on the same sandbox home, to prove that data survives a restart.
        case relaunch
        /// macOS: opens the context menu with a right-click, without the 1 s press `longPress` does on iOS.
        case rightClick
        /// Two quick taps (iOS) or a double-click (macOS), e.g. rename in place.
        case doubleTap
        /// macOS: moves the pointer over the element, for tooltips and buttons that show on hover.
        case hover
        /// Presses the selected element and drags it onto the element `to` selects, e.g. to reorder outline items.
        case dragAndDrop
        /// Keeps this step's picture even with `SCENARIO_SHOTS=0`; `name` says what it shows in the report.
        case screenshot
        /// Replaced, when the scenario is loaded, by the steps of the fragment `name` (`codeScenarios/fragments/<name>.fragment.json`).
        case include
        case assertExists, assertNotExists, assertText, assertNotText, assertEnabled, assertDisabled
        /// The label or value has `text` in it, anywhere: for chat replies and log lines that never match exactly.
        case assertTextContains
        /// Exactly `count` elements match the selector (`index` does not apply). Waits up to `timeout` for the count to be reached.
        case assertCount
        /// The element's value (a toggle's "1", a slider's "50%", a field's text) is exactly `text`; assertText also reads label and title.
        case assertValue
        /// The element has keyboard focus.
        case assertFocused

        /// Actions that look an element up and so need a selector.
        var needsSelector: Bool { ![.key, .custom, .pause, .scroll, .relaunch, .screenshot, .include].contains(self) }
        var isAssertion: Bool {
            switch self {
            case .assertExists, .assertNotExists, .assertText, .assertNotText, .assertEnabled, .assertDisabled, .assertTextContains, .assertCount, .assertValue, .assertFocused: true
            default: false
            }
        }
    }

    public var action: Action
    /// Selectors: exactly one of `id` (accessibility identifier), `idPrefix`, `label` (exact visible text: label,
    /// title or value; only for elements that have no id), `labelPrefix` (the start of that text, for text that
    /// changes, e.g. "Translation: "). `index` picks the nth match.
    public var id: String?
    public var idPrefix: String?
    public var label: String?
    public var labelPrefix: String?
    public var index: Int?
    /// `type`: type into whatever has keyboard focus, with no selector. For a field no selector can reach, such as a system alert's.
    public var focused: Bool?
    /// `type`: empty the field first, when it may already hold text from an earlier run.
    public var clear: Bool?
    /// `type`: the text to type. `paste` (iOS): the text to put on the pasteboard and paste into the element, with no typing. `assertText`: the expected label or value. `assertNotText`: text it must not have.
    public var text: String?
    /// Seconds to wait for the element; default 5.
    public var timeout: Double?
    /// `pause`: how long to do nothing, in seconds.
    public var seconds: Double?
    /// `scroll`: `up`, `down`, `left` or `right`.
    public var direction: String?
    /// `assertCount`: how many elements must match.
    public var count: Int?
    /// `dragAndDrop`: where to drop.
    public var to: Target?
    /// `key`: the key to press, with `modifiers` (`command`, `shift`, `option`, `control`).
    public var key: String?
    public var modifiers: [String]?
    /// `custom`: the name of the handler the app registered, e.g. `module.set`.
    public var name: String?
    /// `custom`: what the handler gets. Any JSON; strings inside it may use `${var}`.
    public var args: JSONValue?
    /// `custom`: what the handler's result must satisfy (see `JSONValue.satisfies`). Without it the step passes when the handler succeeds.
    public var expect: JSONValue?
    /// Skips this step when the check already holds, e.g. a field that already has the text the step would type.
    /// The step is reported as passed, with "(skipped)" after its target.
    public var unless: Condition?
    /// Set when the step came from an `include` that has an `unless`: the runner checks each guard once, at the first step
    /// that carries it, and skips every step of that include when it holds. Outermost include first.
    public var includeGuards: [IncludeGuard]?

    public init(
        _ action: Action, id: String? = nil, idPrefix: String? = nil, label: String? = nil, labelPrefix: String? = nil, index: Int? = nil, clear: Bool? = nil, focused: Bool? = nil,
        text: String? = nil, timeout: Double? = nil, seconds: Double? = nil, key: String? = nil, modifiers: [String]? = nil,
        name: String? = nil, args: JSONValue? = nil, expect: JSONValue? = nil, unless: Condition? = nil,
        direction: String? = nil, count: Int? = nil, to: Target? = nil
    ) {
        self.to = to
        self.direction = direction
        self.count = count
        self.action = action
        self.id = id
        self.idPrefix = idPrefix
        self.label = label
        self.labelPrefix = labelPrefix
        self.index = index
        self.clear = clear
        self.focused = focused
        self.text = text
        self.timeout = timeout
        self.seconds = seconds
        self.key = key
        self.modifiers = modifiers
        self.name = name
        self.args = args
        self.expect = expect
        self.unless = unless
    }

    /// Whether one of id, idPrefix, label, labelPrefix is given.
    public var hasSelector: Bool { [id, idPrefix, label, labelPrefix].contains { $0 != nil } }

    /// What the step points at, for logs and reports. Never the typed text or a custom step's args: they can be secrets.
    public var target: String {
        if let id { return "id \(id)" }
        if let idPrefix { return "idPrefix \(idPrefix)" }
        if let label { return "label \(label)" }
        if let labelPrefix { return "labelPrefix \(labelPrefix)" }
        if let key { return "key \(key)" }
        if let name { return name }
        return ""
    }
}

/// Where a `dragAndDrop` ends: one selector, like the step's own.
public struct Target: Codable, Equatable, Sendable {
    public var id: String?
    public var idPrefix: String?
    public var label: String?
    public var labelPrefix: String?

    public init(id: String? = nil, idPrefix: String? = nil, label: String? = nil, labelPrefix: String? = nil) {
        self.id = id; self.idPrefix = idPrefix; self.label = label; self.labelPrefix = labelPrefix
    }

    var fields: [String] { [id, idPrefix, label, labelPrefix].compactMap { $0 } }
    /// The target as a step, so the runner finds it with the same code.
    public var step: Step { Step(.assertExists, id: id, idPrefix: idPrefix, label: label, labelPrefix: labelPrefix) }
}

/// An `include`'s `unless`, copied onto each step the include expands to. `id` tells one include from another.
public struct IncludeGuard: Codable, Equatable, Sendable {
    public var id: Int
    public var unless: Condition
}

/// A step's `unless`: an assert (assertExists, assertText, ...) with one selector. It never fails the run: when it
/// holds, the step it belongs to is skipped. Its own type, not a `Step`, so a step cannot nest steps.
public struct Condition: Codable, Equatable, Sendable {
    public var action: Step.Action
    public var id: String?
    public var idPrefix: String?
    public var label: String?
    public var labelPrefix: String?
    public var index: Int?
    public var text: String?
    public var count: Int?
    /// Seconds to wait for the element; default 2, kept short because a condition that does not hold always waits the full time.
    public var timeout: Double?

    public init(_ action: Step.Action, id: String? = nil, idPrefix: String? = nil, label: String? = nil, labelPrefix: String? = nil, index: Int? = nil,
                text: String? = nil, timeout: Double? = nil, count: Int? = nil) {
        self.count = count
        self.action = action
        self.id = id
        self.idPrefix = idPrefix
        self.label = label
        self.labelPrefix = labelPrefix
        self.index = index
        self.text = text
        self.timeout = timeout
    }

    /// The check as a step, so the runner runs it with the same code as an assert step.
    public var step: Step { Step(action, id: id, idPrefix: idPrefix, label: label, labelPrefix: labelPrefix, index: index, text: text, timeout: timeout ?? 2, count: count) }
}

public extension Scenario {
    /// What it runs on, which also picks its config (`config.ios.json` for `ios`): `ios` for an iOS-only scenario, else `macos`.
    var runPlatform: String { platforms == ["ios"] ? "ios" : "macos" }

    /// Static checks, no app needed. Empty = fine. `customActions` is the app's declared list (config.json); without it
    /// custom step names and args are not checked.
    func problems(customActions: [CustomActionSpec]? = nil) -> [String] {
        var out: [String] = []
        if schemaVersion != Self.supportedSchemaVersion {
            out.append("schemaVersion \(schemaVersion) is not supported (expected \(Self.supportedSchemaVersion))")
        }
        if steps.isEmpty { out.append("no steps") }
        if bundleId != nil, steps.contains(where: { $0.action == .custom }) {
            out.append("bundleId: custom steps only reach the app under test, not another app")
        }
        // A custom step with `expect` reads state back and compares it, so it is an assert too.
        if let last = steps.last, !last.action.isAssertion, !(last.action == .custom && last.expect != nil) {
            out.append("must end with an assert step, or it can pass while checking nothing")
        }
        for (i, step) in steps.enumerated() {
            let n = i + 1
            let selectors = [step.id, step.idPrefix, step.label, step.labelPrefix].compactMap { $0 }.count
            if step.action == .type, step.focused == true {
                if selectors > 0 { out.append("step \(n) (type): focused takes no selector (id, idPrefix, label, labelPrefix)") }
            } else if step.action.needsSelector, selectors != 1 {
                out.append("step \(n) (\(step.action.rawValue)): give exactly one of id, idPrefix, label, labelPrefix")
            }
            if step.action == .key, step.key == nil { out.append("step \(n) (key): missing key") }
            if step.action == .include { out.append("step \(n) (include): not expanded; load the scenario from its file") }
            if step.action == .scroll {
                if !["up", "down", "left", "right"].contains(step.direction) { out.append("step \(n) (scroll): direction must be up, down, left or right") }
                if selectors > 1 { out.append("step \(n) (scroll): give at most one of id, idPrefix, label, labelPrefix") }
            }
            if step.action == .dragAndDrop {
                if step.to?.fields.count != 1 { out.append("step \(n) (dragAndDrop): to needs exactly one of id, idPrefix, label, labelPrefix") }
                for field in step.to?.fields ?? [] {
                    do { _ = try Variables.resolve(field, vars: vars ?? [:], env: [:], allowUnsetEnv: true) } catch { out.append("step \(n) (dragAndDrop): \(error)") }
                }
            }
            if step.action == .screenshot {
                if step.name?.isEmpty != false { out.append("step \(n) (screenshot): missing name") }
                if selectors > 0 { out.append("step \(n) (screenshot): takes no selector (id, idPrefix, label, labelPrefix)") }
            }
            if step.action == .relaunch, selectors > 0 { out.append("step \(n) (relaunch): takes no selector (id, idPrefix, label, labelPrefix)") }
            if step.action == .assertCount {
                if (step.count ?? -1) < 0 { out.append("step \(n) (assertCount): missing count") }
                if step.index != nil { out.append("step \(n) (assertCount): index does not apply, it counts every match") }
            }
            if step.action == .pause {
                if (step.seconds ?? 0) <= 0 { out.append("step \(n) (pause): seconds must be more than 0") }
                if selectors > 0 { out.append("step \(n) (pause): takes no selector (id, idPrefix, label, labelPrefix)") }
            }
            if step.action == .custom {
                if step.name?.isEmpty != false { out.append("step \(n) (custom): missing name") }
                if selectors > 0 { out.append("step \(n) (custom): takes no selector (id, idPrefix, label, labelPrefix)") }
                if let customActions, let name = step.name, !name.isEmpty {
                    let customActions = customActions + CustomActionSpec.builtIn
                    if let spec = customActions.first(where: { $0.name == name }) {
                        out += spec.problems(for: step.args).map { "step \(n) (custom \(name)): \($0)" }
                    } else {
                        let names = customActions.map(\.name).sorted().joined(separator: ", ")
                        out.append("step \(n) (custom): unknown custom action '\(name)'; declared: \(names.isEmpty ? "none" : names)")
                    }
                }
                for value in [step.args, step.expect].compactMap({ $0 }) {
                    do { _ = try value.mapStrings { try Variables.resolve($0, vars: vars ?? [:], env: [:], allowUnsetEnv: true) } } catch {
                        out.append("step \(n) (custom): \(error)")
                    }
                }
            }
            if [.type, .paste, .assertText, .assertNotText, .assertTextContains, .assertValue].contains(step.action), step.text == nil {
                out.append("step \(n) (\(step.action.rawValue)): missing text")
            }
            for condition in ([step.unless] + (step.includeGuards ?? []).map(\.unless)).compactMap({ $0 }) {
                if !condition.action.isAssertion { out.append("step \(n) (\(step.action.rawValue)): unless needs an assert action, not \(condition.action.rawValue)") }
                if [condition.id, condition.idPrefix, condition.label, condition.labelPrefix].compactMap({ $0 }).count != 1 {
                    out.append("step \(n) (\(step.action.rawValue)): unless needs exactly one of id, idPrefix, label, labelPrefix")
                }
                if [.assertText, .assertNotText, .assertTextContains, .assertValue].contains(condition.action), condition.text == nil {
                    out.append("step \(n) (\(step.action.rawValue)): unless \(condition.action.rawValue) is missing text")
                }
                if condition.action == .assertCount, (condition.count ?? -1) < 0 { out.append("step \(n) (\(step.action.rawValue)): unless assertCount is missing count") }
                for field in [condition.id, condition.idPrefix, condition.label, condition.labelPrefix, condition.text] {
                    guard let field else { continue }
                    do { _ = try Variables.resolve(field, vars: vars ?? [:], env: [:], allowUnsetEnv: true) } catch {
                        out.append("step \(n) (\(step.action.rawValue)) unless: \(error)")
                    }
                }
            }
            for field in [step.id, step.idPrefix, step.label, step.labelPrefix, step.text] {
                guard let field else { continue }
                do { _ = try Variables.resolve(field, vars: vars ?? [:], env: [:], allowUnsetEnv: true) } catch {
                    out.append("step \(n) (\(step.action.rawValue)): \(error)")
                }
            }
        }
        return out
    }
}
