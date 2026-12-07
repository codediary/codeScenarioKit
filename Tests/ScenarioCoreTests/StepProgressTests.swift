import Foundation
import Testing
@testable import ScenarioCore

@Suite struct StepProgressTests {
    @Test func sentStepArrivesAtTheListener() async throws {
        let (steps, continuation) = AsyncStream<String>.makeStream()
        let port = try #require(StepProgress.listen { continuation.yield($0) })
        StepProgress.send("3/19 paste id account.jid", port: port)
        var iterator = steps.makeAsyncIterator()
        #expect(await iterator.next() == "3/19 paste id account.jid")
    }
}
