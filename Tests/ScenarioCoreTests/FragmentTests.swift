import XCTest
@testable import ScenarioCore

final class FragmentTests: XCTestCase {
    /// A temp `codeScenarios` folder with the given fragments (name: steps JSON) and one scenario file.
    private func project(fragments: [String: String], steps: String, vars: String = "{}") throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "frag-\(UUID().uuidString)/codeScenarios")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "fragments"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "scenarios/a"), withIntermediateDirectories: true)
        for (name, body) in fragments {
            try #"{"schemaVersion":1,"name":"\#(name)","steps":\#(body)}"#.write(to: root.appending(path: "fragments/\(name).fragment.json"), atomically: true, encoding: .utf8)
        }
        let file = root.appending(path: "scenarios/a/s.scenario.json")
        try #"{"schemaVersion":1,"name":"s","vars":\#(vars),"steps":\#(steps)}"#.write(to: file, atomically: true, encoding: .utf8)
        addTeardownBlock { try? fm.removeItem(at: root.deletingLastPathComponent()) }
        return file
    }

    private func loadError(_ file: URL) -> String {
        do { _ = try Scenario.load(from: file); return "" } catch { return "\(error)" }
    }

    func testIncludeIsReplacedByTheFragmentsSteps() throws {
        let file = try project(
            fragments: ["open": #"[{"action":"key","key":",","modifiers":["command"]},{"action":"tap","label":"${tab}"}]"#],
            steps: #"[{"action":"include","name":"open"},{"action":"assertExists","id":"x"}]"#, vars: #"{"tab":"MCP"}"#)
        let scenario = try Scenario.load(from: file)
        XCTAssertEqual(scenario.steps.map(\.action), [.key, .tap, .assertExists])
        XCTAssertEqual(scenario.steps[1].label, "${tab}")  // resolved later, with the scenario's vars
        XCTAssertEqual(scenario.problems(), [])
    }

    func testUnlessOnIncludeGuardsEveryStepOfTheFragment() throws {
        let file = try project(
            fragments: ["login": #"[{"action":"tap","id":"a","unless":{"action":"assertExists","id":"done"}},{"action":"include","name":"inner","unless":{"action":"assertExists","id":"in"}}]"#,
                        "inner": #"[{"action":"tap","id":"b"}]"#],
            steps: #"[{"action":"include","name":"login","unless":{"action":"assertExists","label":"Contacts"}},{"action":"assertExists","id":"x"}]"#)
        let scenario = try Scenario.load(from: file)
        XCTAssertEqual(scenario.steps.map(\.id), ["a", "b", "x"])
        let outer = try XCTUnwrap(scenario.steps[0].includeGuards?.first)
        XCTAssertEqual(outer.unless.label, "Contacts")
        XCTAssertEqual(scenario.steps[0].unless?.id, "done")  // the step's own unless stays
        XCTAssertEqual(scenario.steps[1].includeGuards?.map(\.id), [outer.id, scenario.steps[1].includeGuards![1].id])
        XCTAssertEqual(scenario.steps[1].includeGuards?.map(\.unless.id), [nil, "in"])  // outermost first
        XCTAssertNotEqual(scenario.steps[1].includeGuards![0].id, scenario.steps[1].includeGuards![1].id)
        XCTAssertNil(scenario.steps[2].includeGuards)
        XCTAssertEqual(scenario.problems(), [])
        let bad = try project(fragments: ["a": #"[{"action":"tap","id":"a"}]"#],
                              steps: #"[{"action":"include","name":"a","unless":{"action":"tap","id":"x"}},{"action":"assertExists","id":"x"}]"#)
        XCTAssertTrue(try Scenario.load(from: bad).problems().joined().contains("unless needs an assert action"))
    }

    func testFragmentsNestUpToThreeLevels() throws {
        let leaf = #"[{"action":"tap","id":"leaf"}]"#
        let file = try project(
            fragments: ["a": #"[{"action":"include","name":"b"}]"#, "b": #"[{"action":"include","name":"c"}]"#, "c": leaf],
            steps: #"[{"action":"include","name":"a"},{"action":"assertExists","id":"x"}]"#)
        XCTAssertEqual(try Scenario.load(from: file).steps.map(\.id), ["leaf", "x"])
        let deep = try project(
            fragments: ["a": #"[{"action":"include","name":"b"}]"#, "b": #"[{"action":"include","name":"c"}]"#, "c": #"[{"action":"include","name":"d"}]"#, "d": leaf],
            steps: #"[{"action":"include","name":"a"},{"action":"assertExists","id":"x"}]"#)
        XCTAssertTrue(loadError(deep).contains("more than 3 levels"))
    }

    func testCycleMissingFragmentAndBadIncludesAreNamed() throws {
        let cycle = try project(fragments: ["a": #"[{"action":"include","name":"b"}]"#, "b": #"[{"action":"include","name":"a"}]"#],
                                steps: #"[{"action":"include","name":"a"},{"action":"assertExists","id":"x"}]"#)
        XCTAssertTrue(loadError(cycle).contains("cycle a > b > a"))
        let missing = try project(fragments: [:], steps: #"[{"action":"include","name":"nope"},{"action":"assertExists","id":"x"}]"#)
        XCTAssertTrue(loadError(missing).contains("missing fragment"))
        let noName = try project(fragments: [:], steps: #"[{"action":"include"},{"action":"assertExists","id":"x"}]"#)
        XCTAssertTrue(loadError(noName).contains("missing name"))
        let selector = try project(fragments: ["a": "[]"], steps: #"[{"action":"include","name":"a","id":"x"},{"action":"assertExists","id":"x"}]"#)
        XCTAssertTrue(loadError(selector).contains("no selector"))
        let escape = try project(fragments: [:], steps: #"[{"action":"include","name":"../scenarios/a/s"},{"action":"assertExists","id":"x"}]"#)
        XCTAssertTrue(loadError(escape).contains("letters, digits"))
    }

    func testAnUnexpandedIncludeIsAProblem() throws {
        let scenario = try Scenario.load(json: #"{"schemaVersion":1,"name":"s","steps":[{"action":"include","name":"a"},{"action":"assertExists","id":"x"}]}"#)
        XCTAssertTrue(scenario.problems().contains { $0.contains("not expanded") })
    }
}
