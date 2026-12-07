import Network
import ScenarioCore
import XCTest
@testable import ScenarioRunner

/// A stand-in for the app's listener: answers each command with whatever `reply` returns.
private final class FakeApp: @unchecked Sendable {
    let port: UInt16
    let token = "secret"
    private let listener: NWListener
    private(set) var commands: [CustomCommand] = []
    private let lock = NSLock()
    /// Chunks the reply is sent in, with a pause between them.
    var chunkSize: Int?
    var reply: @Sendable (CustomCommand) -> CustomReply = { _ in .success(nil) }

    init() throws {
        port = try HooksClient.freePort()
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { [unowned self] conn in serve(conn) }
        listener.start(queue: .global())
    }

    deinit { listener.cancel() }

    private func serve(_ conn: NWConnection) {
        conn.start(queue: .global())
        let buffer = LockedBuffer()
        func read() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [unowned self] data, _, done, _ in
                if let data, let line = buffer.append(data).first,
                   let command = try? JSONDecoder().decode(CustomCommand.self, from: line) {
                    lock.lock(); commands.append(command); lock.unlock()
                    let answer = command.token == token ? reply(command) : .failure("bad token")
                    let bytes = (try? HooksWire.line(answer)) ?? Data()
                    send(bytes, on: conn)
                } else if !done { read() }
            }
        }
        read()
    }

    private func send(_ bytes: Data, on conn: NWConnection) {
        guard let size = chunkSize else {
            return conn.send(content: bytes, completion: .contentProcessed { _ in conn.cancel() })
        }
        let chunks = stride(from: 0, to: bytes.count, by: size).map { bytes[$0..<min($0 + size, bytes.count)] }
        for (i, chunk) in chunks.enumerated() {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.02 * Double(i)) {
                conn.send(content: Data(chunk), completion: .contentProcessed { _ in if i == chunks.count - 1 { conn.cancel() } })
            }
        }
    }
}

private final class LockedBuffer: @unchecked Sendable {
    private var buffer = LineBuffer()
    private let lock = NSLock()
    func append(_ data: Data) -> [Data] { lock.lock(); defer { lock.unlock() }; return buffer.append(data) }
}

final class HooksClientTests: XCTestCase {
    private func step(_ name: String = "store.getValue", args: JSONValue? = nil, expect: JSONValue? = nil) -> Step {
        Step(.custom, name: name, args: args, expect: expect)
    }

    func testFreePortIsUsable() throws {
        let port = try HooksClient.freePort()
        XCTAssertGreaterThan(port, 1023)
        let params = NWParameters.tcp
        XCTAssertNoThrow(try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!))
    }

    func testSendsTheCommandAndReturnsTheReply() throws {
        let app = try FakeApp()
        app.reply = { _ in .success(.number(42)) }
        let reply = try HooksClient.send(
            CustomCommand(token: app.token, name: "store.getValue", args: .object(["key": .string("price")])),
            port: app.port, timeout: 5)
        XCTAssertEqual(reply, .success(.number(42)))
        XCTAssertEqual(app.commands.first?.name, "store.getValue")
        XCTAssertEqual(app.commands.first?.args, .object(["key": .string("price")]))
    }

    func testReadsAReplyThatArrivesInSmallPiecesAndIsLarge() throws {
        let app = try FakeApp()
        let big = String(repeating: "x", count: 200_000)
        app.chunkSize = 40_000
        app.reply = { _ in .success(.string(big)) }
        let reply = try HooksClient.send(CustomCommand(token: app.token, name: "m", args: nil), port: app.port, timeout: 5)
        XCTAssertEqual(reply.result, .string(big))
    }

    func testSeveralCommandsInARow() throws {
        let app = try FakeApp()
        app.reply = { .success(.string($0.name)) }
        for name in ["a", "b", "c"] {
            let reply = try HooksClient.send(CustomCommand(token: app.token, name: name, args: nil), port: app.port, timeout: 5)
            XCTAssertEqual(reply.result, .string(name))
        }
    }

    func testNobodyListeningFailsAfterTheTimeoutWithAClearMessage() throws {
        let port = try HooksClient.freePort()
        let began = Date()
        XCTAssertThrowsError(try HooksClient.send(CustomCommand(token: "t", name: "m", args: nil), port: port, timeout: 1)) { error in
            XCTAssertTrue("\(error)".contains("not listening"), "\(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 4)
    }

    // MARK: the step itself

    func testAStepThatSucceedsAndMatchesExpectPasses() throws {
        let app = try FakeApp()
        app.reply = { _ in .success(.object(["price": .number(42), "unit": .string("eur")])) }
        XCTAssertNoThrow(try runCustomStep(
            step(expect: .object(["price": .number(42)])), vars: [:], port: app.port, token: app.token, timeout: 5))
    }

    func testAStepWithoutExpectPassesWhenTheHandlerSucceeds() throws {
        let app = try FakeApp()
        XCTAssertNoThrow(try runCustomStep(step(), vars: [:], port: app.port, token: app.token, timeout: 5))
    }

    func testAHandlerErrorFailsTheStepWithItsMessage() throws {
        let app = try FakeApp()
        app.reply = { _ in .failure("module xmpp not found") }
        XCTAssertThrowsError(try runCustomStep(step(), vars: [:], port: app.port, token: app.token, timeout: 5)) { error in
            XCTAssertTrue("\(error)".contains("module xmpp not found"), "\(error)")
        }
    }

    func testAResultThatMissesExpectFailsWithoutPrintingTheValues() throws {
        let app = try FakeApp()
        app.reply = { _ in .success(.string("the-secret-result")) }
        XCTAssertThrowsError(try runCustomStep(
            step(expect: .string("the-secret-expectation")), vars: [:], port: app.port, token: app.token, timeout: 5)
        ) { error in
            let text = "\(error)"
            XCTAssertTrue(text.contains("expect"), text)
            XCTAssertFalse(text.contains("the-secret"), text)
        }
    }

    func testVariablesAreResolvedInArgsBeforeSending() throws {
        let app = try FakeApp()
        try runCustomStep(
            step(args: .object(["module": .string("${m}"), "on": .bool(false)])), vars: ["m": "xmpp"],
            port: app.port, token: app.token, timeout: 5)
        XCTAssertEqual(app.commands.first?.args, .object(["module": .string("xmpp"), "on": .bool(false)]))
    }

    func testAWrongTokenIsRefused() throws {
        let app = try FakeApp()
        XCTAssertThrowsError(try runCustomStep(step(), vars: [:], port: app.port, token: "wrong", timeout: 5)) { error in
            XCTAssertTrue("\(error)".contains("bad token"), "\(error)")
        }
    }
}
