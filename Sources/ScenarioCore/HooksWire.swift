import Foundation

/// What a custom step sends to the app, and what comes back: one JSON message per line over a
/// loopback connection. Shared by the runner (client) and `ScenarioHooks` (the app's listener).
public struct CustomCommand: Codable, Equatable, Sendable {
    public var token: String
    public var name: String
    public var args: JSONValue?

    public init(token: String, name: String, args: JSONValue?) {
        self.token = token
        self.name = name
        self.args = args
    }
}

public struct CustomReply: Codable, Equatable, Sendable {
    public var ok: Bool
    public var result: JSONValue?
    public var error: String?

    public init(ok: Bool, result: JSONValue?, error: String?) {
        self.ok = ok
        self.result = result
        self.error = error
    }

    public static func success(_ result: JSONValue? = nil) -> CustomReply { CustomReply(ok: true, result: result, error: nil) }
    public static func failure(_ message: String) -> CustomReply { CustomReply(ok: false, result: nil, error: message) }
}

public enum HooksWire {
    /// Launch environment the runner sets and the app reads: the loopback port and a one-run secret.
    public static let portKey = "SCENARIO_HOOKS_PORT"
    public static let tokenKey = "SCENARIO_HOOKS_TOKEN"

    /// The message as JSON plus the terminating newline. JSON escapes a newline inside a string, so the
    /// terminator is the only raw newline.
    public static func line<T: Encodable>(_ message: T) throws -> Data {
        var data = try JSONEncoder().encode(message)
        data.append(10)
        return data
    }
}

/// Cuts a byte stream into lines: chunks can split a message or hold several. A line is returned
/// without its newline, and only once the newline has arrived.
public struct LineBuffer: Sendable {
    private var pending = Data()

    public init() {}

    public mutating func append(_ chunk: Data) -> [Data] {
        pending.append(chunk)
        var lines: [Data] = []
        while let end = pending.firstIndex(of: 10) {
            lines.append(Data(pending[pending.startIndex..<end]))
            pending.removeSubrange(pending.startIndex...end)
        }
        return lines
    }
}
