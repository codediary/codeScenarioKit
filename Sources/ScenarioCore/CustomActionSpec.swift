import Foundation

/// One custom action an app declares in `codeScenarios/config.json`, so `validate` can check a scenario against it and
/// an agent can list what exists. `args` maps an arg name to a type: string, number, bool, object, array or any. A name
/// ending in `?` is optional. `returns` is documentation only.
public struct CustomActionSpec: Codable, Equatable, Sendable {
    public var name: String
    public var summary: String?
    public var args: [String: String]?
    public var returns: String?

    public init(name: String, summary: String?, args: [String: String]?, returns: String?) {
        self.name = name
        self.summary = summary
        self.args = args
        self.returns = returns
    }

    /// What is wrong with `given` as this action's args. Empty = fine.
    public func problems(for given: JSONValue?) -> [String] {
        let fields: [String: JSONValue]
        switch given {
        case nil: fields = [:]
        case .object(let object)?: fields = object
        default: return ["args must be an object"]
        }
        var out: [String] = []
        var known = Set<String>()
        for (declared, type) in (args ?? [:]).sorted(by: { $0.key < $1.key }) {
            let optional = declared.hasSuffix("?")
            let name = optional ? String(declared.dropLast()) : declared
            known.insert(name)
            guard let value = fields[name] else {
                if !optional { out.append("missing arg '\(name)'") }
                continue
            }
            if !Self.value(value, isOfType: type) { out.append("arg '\(name)' must be \(type)") }
        }
        for key in fields.keys.sorted() where !known.contains(key) { out.append("unknown arg '\(key)'") }
        return out
    }

    private static func value(_ value: JSONValue, isOfType type: String) -> Bool {
        switch (type, value) {
        case ("string", .string), ("number", .number), ("bool", .bool), ("object", .object), ("array", .array): true
        case ("string", _), ("number", _), ("bool", _), ("object", _), ("array", _): false
        default: true  // any, and a type name we do not know: do not block the scenario
        }
    }
}

public extension CustomActionSpec {
    static let fakeCameraName = "scenario.fakeCamera"

    /// Actions `ScenarioHooks` registers itself, so `validate` accepts them without a `customActions` entry.
    static let builtIn = [
        CustomActionSpec(
            name: fakeCameraName, summary: "Make the app's camera return this image file (no path clears it)",
            args: ["path?": "string"], returns: nil)
    ]
}
