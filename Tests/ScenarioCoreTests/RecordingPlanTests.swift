import XCTest
@testable import ScenarioCore

final class RecordingPlanTests: XCTestCase {
    let scheme = """
        <TestAction buildConfiguration = "Debug-Dev">
              <TestPlans>
                 <TestPlanReference
                    reference = "container:UITests/App-UI.xctestplan">
                 </TestPlanReference>
                 <TestPlanReference
                    reference = "container:Tests/Default.xctestplan"
                    default = "YES">
                 </TestPlanReference>
              </TestPlans>
           </TestAction>
        """

    func testPicksTheDefaultPlan() {
        XCTAssertEqual(RecordingPlan.defaultPlan(inScheme: scheme), "Tests/Default.xctestplan")
        let noDefault = scheme.replacingOccurrences(of: "default = \"YES\"", with: "")
        XCTAssertNil(RecordingPlan.defaultPlan(inScheme: noDefault), "two plans and no default: no guess")
        XCTAssertNil(RecordingPlan.defaultPlan(inScheme: "<TestAction></TestAction>"))
    }

    func testFindsTheTargetAndListsItInPlaceOfThePlans() throws {
        let plan = """
            { "testTargets": [
                { "target": { "containerPath": "container:App.xcodeproj", "identifier": "AAA", "name": "AppTests" } },
                { "target": { "containerPath": "container:App.xcodeproj", "identifier": "BBB", "name": "AppUITests" } } ] }
            """
        let target = try XCTUnwrap(RecordingPlan.target(named: "AppUITests", inPlan: Data(plan.utf8)))
        XCTAssertEqual(target, RecordingPlan.Target(identifier: "BBB", name: "AppUITests", containerPath: "container:App.xcodeproj"))
        XCTAssertNil(RecordingPlan.target(named: "Missing", inPlan: Data(plan.utf8)))

        let rewritten = RecordingPlan.scheme(scheme, testing: target)
        XCTAssertFalse(rewritten.contains("TestPlan"))
        XCTAssertTrue(rewritten.contains(#"BlueprintIdentifier = "BBB""#))
        XCTAssertTrue(rewritten.contains(#"BuildableName = "AppUITests.xctest""#))
        XCTAssertTrue(rewritten.contains(#"buildConfiguration = "Debug-Dev""#))
    }
}
