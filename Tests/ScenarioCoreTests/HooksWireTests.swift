import XCTest
@testable import ScenarioCore

final class HooksWireTests: XCTestCase {
    func testALineIsOneJSONMessageEndedByANewline() throws {
        let command = CustomCommand(token: "t", name: "store.set", args: .object(["note": .string("two\nlines")]))
        let line = try HooksWire.line(command)
        XCTAssertEqual(line.last, 10)
        // a newline inside a string is escaped, so the only raw newline is the terminator
        XCTAssertEqual(line.filter { $0 == 10 }.count, 1)
        XCTAssertEqual(try JSONDecoder().decode(CustomCommand.self, from: line.dropLast()), command)
    }

    func testReplyHelpers() throws {
        XCTAssertEqual(CustomReply.success(.number(1)), CustomReply(ok: true, result: .number(1), error: nil))
        XCTAssertEqual(CustomReply.failure("nope"), CustomReply(ok: false, result: nil, error: "nope"))
        let decoded = try JSONDecoder().decode(CustomReply.self, from: Data(#"{"ok":true}"#.utf8))
        XCTAssertEqual(decoded, CustomReply(ok: true, result: nil, error: nil))
    }

    func testLineBufferJoinsChunksThatSplitAMessage() {
        var buffer = LineBuffer()
        XCTAssertEqual(buffer.append(Data("{\"a\":".utf8)), [])
        XCTAssertEqual(buffer.append(Data("1}\n".utf8)), [Data("{\"a\":1}".utf8)])
    }

    func testLineBufferSplitsChunksThatHoldSeveralMessages() {
        var buffer = LineBuffer()
        let lines = buffer.append(Data("one\ntwo\nthr".utf8))
        XCTAssertEqual(lines, [Data("one".utf8), Data("two".utf8)])
        XCTAssertEqual(buffer.append(Data("ee\n".utf8)), [Data("three".utf8)])
    }

    func testLineBufferKeepsAMultiByteCharacterSplitAcrossChunks() {
        var buffer = LineBuffer()
        let bytes = Array("é\n".utf8)  // 2-byte character, then the newline
        XCTAssertEqual(buffer.append(Data(bytes[..<1])), [])
        XCTAssertEqual(buffer.append(Data(bytes[1...])), [Data("é".utf8)])
    }
}
