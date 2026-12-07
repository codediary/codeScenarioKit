import XCTest
@testable import ScenarioCore

final class ScenarioCoreTests: XCTestCase {
    func testDecodesAScenarioFile() throws {
        let json = """
        {"schemaVersion":1,"name":"Add","vars":{"n":"A"},"steps":[
          {"action":"tap","id":"add"},
          {"action":"type","id":"name","text":"${n}"},
          {"action":"assertExists","label":"A"}]}
        """
        let scenario = try JSONDecoder().decode(Scenario.self, from: Data(json.utf8))
        XCTAssertEqual(scenario.steps.map(\.action), [.tap, .type, .assertExists])
        XCTAssertEqual(scenario.problems(), [])
    }

    func testVariables() throws {
        XCTAssertEqual(try Variables.resolve("a ${x} b", vars: ["x": "1"]), "a 1 b")
        XCTAssertEqual(try Variables.resolve("${ENV:K}", vars: [:], env: ["K": "secret"]), "secret")
        XCTAssertThrowsError(try Variables.resolve("${nope}", vars: [:]))
        XCTAssertThrowsError(try Variables.resolve("${ENV:K}", vars: [:], env: [:]))
        XCTAssertThrowsError(try Variables.resolve("${open", vars: [:]))
    }

    func testValidationCatchesTheRulesInTheOutline() {
        let noAssert = Scenario(name: "n", steps: [Step(.tap, id: "a")])
        XCTAssertTrue(noAssert.problems().contains { $0.contains("assert") })
        let noSelector = Scenario(name: "n", steps: [Step(.assertExists)])
        XCTAssertTrue(noSelector.problems().contains { $0.contains("exactly one") })
        let twoSelectors = Scenario(name: "n", steps: [Step(.assertExists, id: "a", label: "b")])
        XCTAssertTrue(twoSelectors.problems().contains { $0.contains("exactly one") })
        let labelAndPrefix = Scenario(name: "n", steps: [Step(.assertExists, label: "a", labelPrefix: "b")])
        XCTAssertTrue(labelAndPrefix.problems().contains { $0.contains("exactly one") })
        XCTAssertEqual(Scenario(name: "n", steps: [Step(.assertExists, labelPrefix: "Translation: ")]).problems(), [])
        XCTAssertEqual(Scenario(name: "n", steps: [Step(.scrollTo, label: "Korean"), Step(.assertExists, label: "Korean")]).problems(), [])
        XCTAssertTrue(Scenario(name: "n", steps: [Step(.scrollTo), Step(.assertExists, id: "a")]).problems().contains { $0.contains("exactly one") })
        XCTAssertEqual(Scenario(name: "n", steps: [Step(.pause, seconds: 60), Step(.assertExists, id: "a")]).problems(), [])
        XCTAssertTrue(Scenario(name: "n", steps: [Step(.pause), Step(.assertExists, id: "a")]).problems().contains { $0.contains("seconds") })
        XCTAssertTrue(Scenario(name: "n", steps: [Step(.pause, id: "a", seconds: 1), Step(.assertExists, id: "a")]).problems().contains { $0.contains("no selector") })
        let otherApp = Scenario(name: "n", bundleId: "com.apple.Preferences", steps: [Step(.custom, name: "x"), Step(.assertExists, id: "a")])
        XCTAssertTrue(otherApp.problems().contains { $0.contains("bundleId") })
        let badVar = Scenario(name: "n", steps: [Step(.type, id: "a", text: "${missing}"), Step(.assertExists, id: "a")])
        XCTAssertTrue(badVar.problems().contains { $0.contains("unknown variable") })
        let ok = Scenario(name: "n", steps: [Step(.key, key: ",", modifiers: ["command"]), Step(.assertExists, id: "a")])
        XCTAssertEqual(ok.problems(), [])
    }

    func testNewActionsAreValidated() throws {
        func problems(_ steps: Step...) -> [String] { Scenario(name: "n", steps: steps + [Step(.assertExists, id: "a")]).problems() }
        XCTAssertEqual(problems(Step(.scroll, direction: "down"), Step(.scroll, id: "list", direction: "up"), Step(.relaunch), Step(.rightClick, id: "a"), Step(.doubleTap, id: "a"),
                                Step(.assertTextContains, id: "a", text: "x"), Step(.assertCount, idPrefix: "msg", count: 3)), [])
        XCTAssertTrue(problems(Step(.scroll)).contains { $0.contains("direction") })
        XCTAssertTrue(problems(Step(.scroll, id: "a", label: "b", direction: "up")).contains { $0.contains("at most one") })
        XCTAssertTrue(problems(Step(.relaunch, id: "a")).contains { $0.contains("no selector") })
        XCTAssertTrue(problems(Step(.assertCount, id: "a")).contains { $0.contains("missing count") })
        XCTAssertTrue(problems(Step(.assertTextContains, id: "a")).contains { $0.contains("missing text") })
        XCTAssertTrue(problems(Step(.rightClick)).contains { $0.contains("exactly one") })
        let json = #"{"schemaVersion":1,"name":"n","steps":[{"action":"assertCount","idPrefix":"m","count":2}]}"#
        let step = try Scenario.load(json: json).steps[0]
        XCTAssertEqual(step.count, 2)
        XCTAssertEqual(Condition(.assertCount, idPrefix: "m", count: 2).step.count, 2)
    }

    func test9bActionsAreValidated() {
        func problems(_ steps: Step...) -> [String] { Scenario(name: "n", steps: steps + [Step(.assertExists, id: "a")]).problems() }
        XCTAssertEqual(problems(Step(.hover, id: "a"), Step(.dragAndDrop, id: "a", to: Target(id: "b")), Step(.screenshot, name: "full"),
                                Step(.assertValue, id: "a", text: "1"), Step(.assertFocused, id: "a")), [])
        XCTAssertTrue(problems(Step(.dragAndDrop, id: "a")).contains { $0.contains("to needs") })
        XCTAssertTrue(problems(Step(.dragAndDrop, id: "a", to: Target(id: "b", label: "c"))).contains { $0.contains("to needs") })
        XCTAssertTrue(problems(Step(.screenshot)).contains { $0.contains("missing name") })
        XCTAssertTrue(problems(Step(.assertValue, id: "a")).contains { $0.contains("missing text") })
        XCTAssertTrue(problems(Step(.assertFocused)).contains { $0.contains("exactly one") })
        XCTAssertTrue(problems(Step(.hover)).contains { $0.contains("exactly one") })
    }

    func testUnlessDecodesAndIsValidated() throws {
        let json = """
            { "schemaVersion": 1, "name": "n", "steps": [
              { "action": "paste", "id": "user", "text": "${ENV:SCENARIO_USER}",
                "unless": { "action": "assertText", "id": "user", "index": 1, "text": "${ENV:SCENARIO_USER}" } },
              { "action": "assertExists", "id": "user" } ] }
            """
        let scenario = try Scenario.load(json: json)
        XCTAssertEqual(scenario.steps[0].unless, Condition(.assertText, id: "user", index: 1, text: "${ENV:SCENARIO_USER}"))
        XCTAssertEqual(scenario.steps[0].unless?.step.timeout, 2)
        XCTAssertEqual(scenario.problems(), [])

        let notAssert = Scenario(name: "n", steps: [Step(.tap, id: "a", unless: Condition(.tap, id: "a")), Step(.assertExists, id: "a")])
        XCTAssertTrue(notAssert.problems().contains { $0.contains("unless needs an assert action") })
        let noSelector = Scenario(name: "n", steps: [Step(.tap, id: "a", unless: Condition(.assertExists)), Step(.assertExists, id: "a")])
        XCTAssertTrue(noSelector.problems().contains { $0.contains("unless needs exactly one") })
        let noText = Scenario(name: "n", steps: [Step(.tap, id: "a", unless: Condition(.assertText, id: "a")), Step(.assertExists, id: "a")])
        XCTAssertTrue(noText.problems().contains { $0.contains("missing text") })
    }

    func testOnlyTheFirstClaimWins() {
        let shot = OneShot()
        XCTAssertFalse(shot.isClaimed)
        XCTAssertTrue(shot.claim())
        XCTAssertFalse(shot.claim())
        XCTAssertTrue(shot.isClaimed)
    }

    func testExactlyOneOfManyConcurrentClaimsWins() {
        let shot = OneShot()
        let wins = NSLock()
        var count = 0
        DispatchQueue.concurrentPerform(iterations: 200) { _ in
            if shot.claim() { wins.lock(); count += 1; wins.unlock() }
        }
        XCTAssertEqual(count, 1)
    }
}
