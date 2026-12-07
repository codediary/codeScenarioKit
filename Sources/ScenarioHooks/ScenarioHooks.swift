import Foundation
import ScenarioCore
#if DEBUG || SCENARIO_HOOKS
import Network
import os
#endif

/// The app's side of custom scenario actions. An app registers a handler per name and calls
/// `startIfRequested()` once at launch; a scenario step `{ "action": "custom", "name": ... }` then reaches the
/// handler through a loopback listener.
///
/// The real code exists only in a Debug build or one built with `SCENARIO_HOOKS` (the ui-scenario CLI sets it for
/// the scenario copy, which is never shipped). In any other build both functions do nothing and nothing listens.
public enum ScenarioHooks {
    /// What a handler gets (`args` of the step) and returns (`result`, compared with the step's `expect`).
    /// A thrown error becomes the step's failure message.
    public typealias Handler = @Sendable (JSONValue?) async throws -> JSONValue?

    #if DEBUG || SCENARIO_HOOKS
    private struct State {
        var handlers: [String: Handler] = [:]
        var listener: NWListener?
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())
    private static let log = Logger(subsystem: "ScenarioHooks", category: "listener")
    private static let camera = OSAllocatedUnfairLock<Data?>(initialState: nil)

    /// Image bytes a scenario set with the built-in `scenario.fakeCamera` action, or nil. The app's capture code
    /// returns these instead of opening the camera when this is non-nil (the Simulator has no camera).
    public static var fakeCameraImage: Data? { camera.withLock { $0 } }

    private struct Failure: Error, CustomStringConvertible { let description: String }

    /// `{ "path": "/abs/cat.jpg" }` loads that file as the next photo; no `path` clears it. The path is read on the
    /// machine the app runs on, which for the Simulator is the host.
    private static func fakeCamera(_ args: JSONValue?) throws -> JSONValue? {
        guard case .object(let fields)? = args, case .string(let path)? = fields["path"] else {
            camera.withLock { $0 = nil }
            return nil
        }
        guard let data = FileManager.default.contents(atPath: path) else { throw Failure(description: "cannot read \(path)") }
        camera.withLock { $0 = data }
        return nil
    }

    public static func register(_ name: String, _ handler: @escaping Handler) {
        state.withLock { $0.handlers[name] = handler }
    }

    /// Starts listening when the runner asked for it: it set a port and a token in the launch environment and, on
    /// macOS, the app runs in sandbox mode (`-uiTestSandbox`). Returns whether it listens. Handlers run off the main
    /// thread; a handler hops to the actor it needs.
    @discardableResult
    public static func startIfRequested(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Bool {
        #if os(macOS)
        guard arguments.contains("-uiTestSandbox") else { return false }
        #endif
        guard let port = environment[HooksWire.portKey].flatMap(UInt16.init), let token = environment[HooksWire.tokenKey],
              !token.isEmpty
        else { return false }
        return start(port: port, token: token)
    }

    static func start(port: UInt16, token: String) -> Bool {
        stop()
        register(CustomActionSpec.fakeCameraName, fakeCamera)
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback  // never reachable from the network
        guard let nwPort = NWEndpoint.Port(rawValue: port), let listener = try? NWListener(using: parameters, on: nwPort) else {
            log.error("cannot listen on 127.0.0.1:\(port)")
            return false
        }
        listener.stateUpdateHandler = { if case .failed(let error) = $0 { log.error("listener failed: \(error.localizedDescription)") } }
        listener.newConnectionHandler = { serve($0, token: token) }
        listener.start(queue: .global())
        state.withLock { $0.listener = listener }
        return true
    }

    static func stop() {
        state.withLock {
            $0.listener?.cancel()
            $0.listener = nil
        }
    }

    private static func serve(_ connection: NWConnection, token: String) {
        connection.start(queue: .global())
        let buffer = OSAllocatedUnfairLock(initialState: LineBuffer())
        func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let data, let line = buffer.withLock({ $0.append(data) }).first {
                    Task {
                        let reply = await answer(line, token: token)
                        connection.send(content: try? HooksWire.line(reply), completion: .contentProcessed { _ in connection.cancel() })
                    }
                } else if error != nil || isComplete {
                    connection.cancel()
                } else {
                    read()
                }
            }
        }
        read()
    }

    private static func answer(_ line: Data, token: String) async -> CustomReply {
        guard let command = try? JSONDecoder().decode(CustomCommand.self, from: line) else { return .failure("malformed command") }
        guard command.token == token else { return .failure("bad token") }
        guard let handler = state.withLock({ $0.handlers[command.name] }) else {
            return .failure("unknown custom action \(command.name)")
        }
        do { return .success(try await handler(command.args)) } catch { return .failure("\(error)") }
    }
    #else
    public static var fakeCameraImage: Data? { nil }

    public static func register(_ name: String, _ handler: @escaping Handler) {}

    @discardableResult
    public static func startIfRequested(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Bool { false }
    #endif
}
