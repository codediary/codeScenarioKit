import Foundation
import Network
import ScenarioCore

/// The runner's side of a custom step: sends one command to the listener inside the app over
/// loopback and waits for the reply. The same code works on macOS, the simulator and a real iPhone,
/// because the runner and the app are always on the same device.
public enum HooksClient {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    /// A port the app can bind: a random one in the dynamic range, skipping any that is in use right now. The UI test
    /// runner is sandboxed and may not bind a socket at all; then the check cannot run and the random port is used as
    /// it is (the app reports a clash in its log and the step fails after its timeout).
    public static func freePort() throws -> UInt16 {
        for _ in 0..<20 {
            let port = UInt16.random(in: 49152...60000)
            switch canBind(port) {
            case .free, .unknown: return port
            case .inUse: continue
            }
        }
        throw Failure("no free loopback port found")
    }

    private enum Probe { case free, inUse, unknown }

    private static func canBind(_ port: UInt16) -> Probe {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return .unknown }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = port.bigEndian
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if result == 0 { return .free }
        return errno == EADDRINUSE ? .inUse : .unknown
    }

    /// Sends the command and returns the reply. While nothing listens yet (the app may still be starting), the
    /// connection is retried until `timeout`; a command that was sent is never sent again.
    public static func send(_ command: CustomCommand, port: UInt16, timeout: TimeInterval) throws -> CustomReply {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            switch attempt(command, port: port, until: deadline) {
            case .reply(let reply): return reply
            case .refused:
                if Date() >= deadline {
                    throw Failure("app is not listening for custom actions on 127.0.0.1:\(port) (is ScenarioHooks.startIfRequested called?)")
                }
                Thread.sleep(forTimeInterval: 0.25)
            case .noReply: throw Failure("the app did not answer custom action \(command.name) within \(timeout)s")
            case .closed: throw Failure("the app closed the connection without an answer to custom action \(command.name)")
            case .malformed: throw Failure("the app's answer to custom action \(command.name) could not be read")
            }
        }
    }

    private enum Attempt { case reply(CustomReply), refused, noReply, closed, malformed }

    /// Once-only outcome plus what the connection saw, shared between the network queue and the caller.
    private final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Attempt?
        private var buffer = LineBuffer()
        private(set) var sent = false
        let done = DispatchSemaphore(value: 0)

        func finish(_ attempt: Attempt) {
            lock.lock(); defer { lock.unlock() }
            guard value == nil else { return }
            value = attempt
            done.signal()
        }
        func markSent() { lock.lock(); sent = true; lock.unlock() }
        func lines(_ chunk: Data) -> [Data] { lock.lock(); defer { lock.unlock() }; return buffer.append(chunk) }
        var current: Attempt? { lock.lock(); defer { lock.unlock() }; return value }
    }

    private static func attempt(_ command: CustomCommand, port: UInt16, until deadline: Date) -> Attempt {
        guard let payload = try? HooksWire.line(command) else { return .malformed }
        let conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let outcome = Outcome()

        func receive() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let data, !data.isEmpty, let line = outcome.lines(data).first {
                    if let reply = try? JSONDecoder().decode(CustomReply.self, from: line) { outcome.finish(.reply(reply)) }
                    else { outcome.finish(.malformed) }
                    return
                }
                if error != nil || isComplete { outcome.finish(.closed) } else { receive() }
            }
        }

        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                outcome.markSent()
                conn.send(content: payload, completion: .contentProcessed { error in
                    if error != nil { outcome.finish(.closed) } else { receive() }
                })
            case .waiting, .failed:  // refused before we sent anything, or dropped after
                outcome.finish(outcome.sent ? .closed : .refused)
            default: break
            }
        }
        conn.start(queue: .global())
        _ = outcome.done.wait(timeout: .now() + max(deadline.timeIntervalSinceNow, 0.05))
        conn.cancel()
        return outcome.current ?? (outcome.sent ? .noReply : .refused)
    }
}

/// Runs one `custom` step: resolves `${var}` in `args` and `expect`, calls the app, and fails the step when the
/// handler reports an error or the result does not satisfy `expect`. The messages never contain args or results:
/// they can hold secrets and a step's error text ends up in the report.
public func runCustomStep(_ step: Step, vars: [String: String], port: UInt16, token: String, timeout: TimeInterval) throws {
    guard let name = step.name else { throw HooksClient.Failure("custom step has no name") }
    let args = try step.args?.mapStrings { try Variables.resolve($0, vars: vars) }
    let expect = try step.expect?.mapStrings { try Variables.resolve($0, vars: vars) }
    let reply = try HooksClient.send(CustomCommand(token: token, name: name, args: args), port: port, timeout: timeout)
    guard reply.ok else { throw HooksClient.Failure(reply.error ?? "custom action \(name) failed") }
    if let expect, !(reply.result ?? .null).satisfies(expect) {
        throw HooksClient.Failure("result of \(name) does not satisfy expect")
    }
}
