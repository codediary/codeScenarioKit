import Foundation

/// Any JSON value: the `args` of a custom step, and what its handler returns. The kit never looks
/// inside; the app's handler decides what the shape means.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    /// Does this result meet `expected`? An object only has to hold the keys `expected` names (extra keys are
    /// ignored, at any depth); scalars and arrays must match exactly. Numbers compare as numbers (42 is 42.0).
    public func satisfies(_ expected: JSONValue) -> Bool {
        guard case .object(let have) = self, case .object(let want) = expected else { return self == expected }
        return want.allSatisfy { key, value in have[key]?.satisfies(value) ?? false }
    }

    /// The same value with `transform` applied to every string inside it (keys are left alone), so `${var}` can sit
    /// anywhere in `args` and `expect` and the types never change.
    public func mapStrings(_ transform: (String) throws -> String) rethrows -> JSONValue {
        switch self {
        case .string(let s): .string(try transform(s))
        case .array(let items): .array(try items.map { try $0.mapStrings(transform) })
        case .object(let fields): .object(try fields.mapValues { try $0.mapStrings(transform) })
        case .null, .bool, .number: self
        }
    }
}
