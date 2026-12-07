import Foundation

/// `${name}` comes from the scenario's `vars`; `${ENV:NAME}` from the environment, so secrets
/// never sit in a scenario file or a report.
public enum Variables {
    public struct Unresolved: Error, CustomStringConvertible {
        public let placeholder: String
        public var description: String { "unknown variable \(placeholder)" }
    }

    /// `allowUnsetEnv`: static validation has no environment to look in, so it only checks `${name}`.
    public static func resolve(
        _ text: String, vars: [String: String], env: [String: String] = ProcessInfo.processInfo.environment,
        allowUnsetEnv: Bool = false
    ) throws -> String {
        var result = ""
        var rest = text[...]
        while let open = rest.range(of: "${") {
            result += rest[..<open.lowerBound]
            guard let close = rest[open.upperBound...].firstIndex(of: "}") else {
                throw Unresolved(placeholder: String(rest[open.lowerBound...]))
            }
            let name = String(rest[open.upperBound..<close])
            if name.hasPrefix("ENV:") {
                let key = String(name.dropFirst(4))
                if let value = env[key] { result += value } else if !allowUnsetEnv { throw Unresolved(placeholder: "${\(name)}") }
            } else if let value = vars[name] {
                result += value
            } else {
                throw Unresolved(placeholder: "${\(name)}")
            }
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }
}
