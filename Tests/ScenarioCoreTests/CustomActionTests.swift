import XCTest
@testable import ScenarioCore

final class CustomActionTests: XCTestCase {
    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    func testJSONValueKeepsEveryKindOfValueThroughARoundTrip() throws {
        let value = try json(#"{"a":[1,2.5,true,null,"x"],"b":{"c":1}}"#)
        XCTAssertEqual(value, .object([
            "a": .array([.number(1), .number(2.5), .bool(true), .null, .string("x")]),
            "b": .object(["c": .number(1)]),
        ]))
        let again = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(again, value)
    }

    func testResultSatisfiesExpectByTheOutlineRules() throws {
        // numbers compare as numbers; 42 and 42.0 are the same
        XCTAssertTrue(try json("42").satisfies(json("42.0")))
        XCTAssertFalse(try json("42").satisfies(json("43")))
        // an object only has to contain the keys named in expect; extra keys are ignored
        XCTAssertTrue(try json(#"{"price":42,"unit":"eur"}"#).satisfies(json(#"{"price":42}"#)))
        XCTAssertFalse(try json(#"{"unit":"eur"}"#).satisfies(json(#"{"price":42}"#)))
        // that holds inside nested objects too
        XCTAssertTrue(try json(#"{"a":{"b":1,"c":2}}"#).satisfies(json(#"{"a":{"b":1}}"#)))
        // arrays and scalars compare exactly
        XCTAssertTrue(try json("[1,2]").satisfies(json("[1,2]")))
        XCTAssertFalse(try json("[1,2,3]").satisfies(json("[1,2]")))
        XCTAssertFalse(try json("[2,1]").satisfies(json("[1,2]")))
        XCTAssertFalse(try json(#""1""#).satisfies(json("1")))
        XCTAssertTrue(try json("null").satisfies(json("null")))
    }

    func testResolvesVariablesInEveryNestedStringAndKeepsTypes() throws {
        let value = try json(#"{"module":"${m}","list":["${m}",1],"flag":true,"n":{"k":"a-${m}"}}"#)
        let resolved = try value.mapStrings { try Variables.resolve($0, vars: ["m": "xmpp"]) }
        XCTAssertEqual(resolved, try json(#"{"module":"xmpp","list":["xmpp",1],"flag":true,"n":{"k":"a-xmpp"}}"#))
    }

    func testDecodesACustomStep() throws {
        let text = #"""
        {"schemaVersion":1,"name":"n","steps":[
          {"action":"custom","name":"store.getValue","args":{"key":"price"},"expect":42},
          {"action":"assertExists","id":"a"}]}
        """#
        let scenario = try JSONDecoder().decode(Scenario.self, from: Data(text.utf8))
        let step = scenario.steps[0]
        XCTAssertEqual(step.action, .custom)
        XCTAssertEqual(step.name, "store.getValue")
        XCTAssertEqual(step.args, .object(["key": .string("price")]))
        XCTAssertEqual(step.expect, .number(42))
        XCTAssertEqual(step.target, "store.getValue")
        XCTAssertEqual(scenario.problems(), [])
    }

    func testACustomStepWithExpectCountsAsTheClosingAssert() {
        let check = Step(.custom, name: "m.get", expect: .bool(true))
        XCTAssertEqual(Scenario(name: "n", steps: [Step(.tap, id: "a"), check]).problems(), [])
        // without expect it checks nothing, so the scenario still has to end with an assert
        let noExpect = Scenario(name: "n", steps: [Step(.tap, id: "a"), Step(.custom, name: "m.get")])
        XCTAssertTrue(noExpect.problems().contains { $0.contains("assert") })
    }

    // MARK: declared actions (config.json customActions)

    private let declared = [
        CustomActionSpec(name: "module.set", summary: "Switch a module on or off", args: ["module": "string", "on": "bool", "note?": "string"], returns: nil),
        CustomActionSpec(name: "store.get", summary: nil, args: ["key": "string"], returns: "any"),
    ]

    private func scenario(_ step: Step) -> Scenario {
        Scenario(name: "n", steps: [step, Step(.assertExists, id: "a")])
    }

    func testConfigDecodesCustomActions() throws {
        let text = #"""
        {"scheme":"s","uiTestTarget":"t","platform":"macos",
         "customActions":[{"name":"module.set","summary":"Switch","args":{"module":"string","on":"bool"},"returns":"object"}]}
        """#
        let config = try JSONDecoder().decode(ScenarioConfig.self, from: Data(text.utf8))
        XCTAssertEqual(config.customActions?.first?.name, "module.set")
        XCTAssertEqual(config.customActions?.first?.args?["on"], "bool")
        XCTAssertNil(try JSONDecoder().decode(ScenarioConfig.self, from: Data(#"{"scheme":"s","uiTestTarget":"t","platform":"macos"}"#.utf8)).customActions)
        XCTAssertNil(try JSONDecoder().decode(ScenarioConfig.self, from: Data(#"{"scheme":"s","uiTestTarget":"t","platform":"macos"}"#.utf8)).sandboxed, "not sandboxed unless asked")
        XCTAssertEqual(try JSONDecoder().decode(ScenarioConfig.self, from: Data(#"{"scheme":"s","uiTestTarget":"t","platform":"macos","sandboxed":true}"#.utf8)).sandboxed, true)
    }

    func testWithoutADeclarationNothingIsCheckedAgainstNames() {
        let step = Step(.custom, name: "anything.goes", args: .number(1))
        XCTAssertEqual(scenario(step).problems(), [])
        XCTAssertEqual(scenario(step).problems(customActions: nil), [])
    }

    func testAnUnknownNameIsRejectedWhenActionsAreDeclared() {
        let problems = scenario(Step(.custom, name: "module.sett", args: .object([:]))).problems(customActions: declared)
        XCTAssertTrue(problems.contains { $0.contains("unknown custom action") && $0.contains("module.sett") }, "\(problems)")
        XCTAssertTrue(problems.contains { $0.contains("module.set") && $0.contains("store.get") }, "it lists the declared names: \(problems)")
    }

    func testMissingUnknownAndWrongTypeArgsAreRejected() {
        func problems(_ args: JSONValue?) -> [String] {
            scenario(Step(.custom, name: "module.set", args: args)).problems(customActions: declared)
        }
        XCTAssertEqual(problems(.object(["module": .string("xmpp"), "on": .bool(true)])), [])
        XCTAssertEqual(problems(.object(["module": .string("xmpp"), "on": .bool(true), "note": .string("x")])), [])
        XCTAssertTrue(problems(.object(["module": .string("xmpp")])).contains { $0.contains("missing arg 'on'") })
        XCTAssertTrue(problems(nil).contains { $0.contains("missing arg 'module'") })
        XCTAssertTrue(problems(.object(["module": .string("xmpp"), "on": .string("yes")])).contains { $0.contains("'on'") && $0.contains("bool") })
        XCTAssertTrue(problems(.object(["module": .string("xmpp"), "on": .bool(true), "extra": .number(1)])).contains { $0.contains("unknown arg 'extra'") })
        XCTAssertTrue(problems(.string("not an object")).contains { $0.contains("object") })
    }

    func testTheTypeNames() {
        let all = [
            CustomActionSpec(name: "t", summary: nil, args: ["a": "any", "s": "string", "n": "number", "b": "bool", "o": "object", "r": "array"], returns: nil),
        ]
        let good: JSONValue = .object(["a": .null, "s": .string(""), "n": .number(1), "b": .bool(false), "o": .object([:]), "r": .array([])])
        XCTAssertEqual(scenario(Step(.custom, name: "t", args: good)).problems(customActions: all), [])
        let bad: JSONValue = .object(["a": .null, "s": .number(1), "n": .string("1"), "b": .number(0), "o": .array([]), "r": .object([:])])
        let problems = scenario(Step(.custom, name: "t", args: bad)).problems(customActions: all)
        for name in ["'s'", "'n'", "'b'", "'o'", "'r'"] { XCTAssertTrue(problems.contains { $0.contains(name) }, "\(name): \(problems)") }
        XCTAssertFalse(problems.contains { $0.contains("'a'") })
    }

    func testAnActionThatTakesNoArgsAcceptsNone() {
        let none = [CustomActionSpec(name: "ping", summary: nil, args: nil, returns: nil)]
        XCTAssertEqual(scenario(Step(.custom, name: "ping")).problems(customActions: none), [])
        XCTAssertTrue(scenario(Step(.custom, name: "ping", args: .object(["x": .number(1)]))).problems(customActions: none).contains { $0.contains("unknown arg 'x'") })
    }

    func testValidationOfCustomSteps() {
        let end = Step(.assertExists, id: "a")
        let noName = Scenario(name: "n", steps: [Step(.custom), end])
        XCTAssertTrue(noName.problems().contains { $0.contains("custom") && $0.contains("name") })
        let withSelector = Scenario(name: "n", steps: [Step(.custom, id: "x", name: "m.set"), end])
        XCTAssertTrue(withSelector.problems().contains { $0.contains("custom") && $0.contains("selector") })
        let badVariable = Scenario(
            name: "n", steps: [Step(.custom, name: "m.set", args: .object(["k": .array([.string("${missing}")])])), end])
        XCTAssertTrue(badVariable.problems().contains { $0.contains("unknown variable") })
        let badExpect = Scenario(name: "n", steps: [Step(.custom, name: "m.get", expect: .string("${missing}")), end])
        XCTAssertTrue(badExpect.problems().contains { $0.contains("unknown variable") })
        let ok = Scenario(
            name: "n", vars: ["m": "xmpp"],
            steps: [Step(.custom, name: "m.set", args: .object(["module": .string("${m}"), "on": .bool(false)])), end])
        XCTAssertEqual(ok.problems(), [])
        // an unset ENV variable is fine at validate time, like in the other steps
        let env = Scenario(name: "n", steps: [Step(.custom, name: "m.set", args: .string("${ENV:TOKEN}")), end])
        XCTAssertEqual(env.problems(), [])
    }
}
