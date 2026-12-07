import ScenarioCore
import ScenarioRunner
import XCTest
@testable import ScenarioHooks

/// The real listener against the real runner client, over loopback.
final class ScenarioHooksTests: XCTestCase {
    private let token = "secret"

    private func start() throws -> UInt16 {
        let port = try HooksClient.freePort()
        XCTAssertTrue(ScenarioHooks.start(port: port, token: token))
        return port
    }

    private func call(_ name: String, _ args: JSONValue? = nil, port: UInt16, token: String? = nil) throws -> CustomReply {
        try HooksClient.send(CustomCommand(token: token ?? self.token, name: name, args: args), port: port, timeout: 5)
    }

    override func tearDown() { ScenarioHooks.stop() }

    func testARegisteredHandlerGetsTheArgsAndReturnsItsResult() throws {
        ScenarioHooks.register("test.add") { args in
            guard case .object(let a)? = args, case .number(let x)? = a["x"], case .number(let y)? = a["y"] else {
                throw HookFailure("needs x and y")
            }
            return .number(x + y)
        }
        let port = try start()
        let reply = try call("test.add", .object(["x": .number(40), "y": .number(2)]), port: port)
        XCTAssertEqual(reply, .success(.number(42)))
    }

    func testAnAsyncHandlerThatTakesAWhileStillAnswers() throws {
        ScenarioHooks.register("test.slow") { _ in
            try await Task.sleep(nanoseconds: 300_000_000)
            return .string("done")
        }
        let port = try start()
        XCTAssertEqual(try call("test.slow", port: port), .success(.string("done")))
    }

    func testAHandlerThatThrowsAnswersWithItsMessage() throws {
        ScenarioHooks.register("test.fail") { _ in throw HookFailure("module xmpp not found") }
        let port = try start()
        let reply = try call("test.fail", port: port)
        XCTAssertFalse(reply.ok)
        XCTAssertTrue(reply.error?.contains("module xmpp not found") == true, "\(reply)")
    }

    func testFakeCameraLoadsAndClearsTheImage() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "cam-\(UUID().uuidString).jpg")
        try Data([1, 2, 3]).write(to: file)
        let port = try start()
        let name = CustomActionSpec.fakeCameraName
        XCTAssertEqual(try call(name, .object(["path": .string(file.path)]), port: port), .success(nil))
        XCTAssertEqual(ScenarioHooks.fakeCameraImage, Data([1, 2, 3]))
        XCTAssertFalse(try call(name, .object(["path": .string("/nope.jpg")]), port: port).ok)
        XCTAssertEqual(try call(name, port: port), .success(nil))
        XCTAssertNil(ScenarioHooks.fakeCameraImage)
    }

    func testAnUnknownNameIsAnError() throws {
        let port = try start()
        let reply = try call("test.nobody", port: port)
        XCTAssertFalse(reply.ok)
        XCTAssertTrue(reply.error?.contains("test.nobody") == true, "\(reply)")
    }

    func testAWrongTokenNeverReachesTheHandler() throws {
        let called = Flag()
        ScenarioHooks.register("test.guarded") { _ in called.set(); return nil }
        let port = try start()
        let reply = try call("test.guarded", port: port, token: "wrong")
        XCTAssertEqual(reply, .failure("bad token"))
        XCTAssertFalse(called.value)
    }

    func testSeveralCommandsInARowEachGetTheirOwnAnswer() throws {
        ScenarioHooks.register("test.echo") { args in args }
        let port = try start()
        for i in 0..<5 {
            XCTAssertEqual(try call("test.echo", .number(Double(i)), port: port), .success(.number(Double(i))))
        }
    }

    func testItListensOnlyWhenTheRunnerAskedAndTheAppIsInSandboxMode() throws {
        let port = try HooksClient.freePort()
        let env = [HooksWire.portKey: String(port), HooksWire.tokenKey: token]
        // no port and token: nothing starts
        XCTAssertFalse(ScenarioHooks.startIfRequested(environment: [:], arguments: ["-uiTestSandbox"]))
        #if os(macOS)
        // the macOS app must also be in sandbox mode
        XCTAssertFalse(ScenarioHooks.startIfRequested(environment: env, arguments: []))
        #endif
        XCTAssertThrowsError(try HooksClient.send(CustomCommand(token: token, name: "x", args: nil), port: port, timeout: 0.5))
        // both present: it listens
        XCTAssertTrue(ScenarioHooks.startIfRequested(environment: env, arguments: ["-uiTestSandbox"]))
        XCTAssertEqual(try call("test.nobody", port: port).ok, false)
    }
}

private struct HookFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}
