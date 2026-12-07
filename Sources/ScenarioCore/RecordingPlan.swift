import Foundation

/// Screen recording for a scheme that runs a test plan. With a test plan, xcodebuild drops the video of a passing test
/// whatever the scheme's `systemAttachmentLifetime` (and the plan's own `keepAlways` did not help either, checked with
/// Xcode 26). Without a test plan the scheme's setting works. So the recording scheme lists the UI test target directly
/// (`<Testables>`) in place of the plans; the target's id and container come from the scheme's default plan.
public enum RecordingPlan {
    /// A test target as a test plan names it.
    public struct Target: Equatable, Sendable {
        public var identifier: String
        public var name: String
        /// e.g. `container:MyApp.xcodeproj`.
        public var containerPath: String
    }

    /// The scheme's default test plan (`default = "YES"`, else the only one), as the path after `container:`, relative to
    /// the folder that holds the .xcodeproj. Nil when the scheme uses no test plan.
    public static func defaultPlan(inScheme xml: String) -> String? {
        let pattern = #"<TestPlanReference\s+reference\s*=\s*"container:([^"]+)"(\s+default\s*=\s*"YES")?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: xml, range: NSRange(xml.startIndex..., in: xml))
        let chosen = matches.first { $0.range(at: 2).location != NSNotFound } ?? (matches.count == 1 ? matches.first : nil)
        guard let chosen, let path = Range(chosen.range(at: 1), in: xml) else { return nil }
        return String(xml[path])
    }

    /// The test target called `name` in a test plan file.
    public static func target(named name: String, inPlan data: Data) -> Target? {
        guard let plan = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let targets = plan["testTargets"] as? [[String: Any]] else { return nil }
        for entry in targets {
            guard let target = entry["target"] as? [String: Any], target["name"] as? String == name,
                  let identifier = target["identifier"] as? String, let container = target["containerPath"] as? String else { continue }
            return Target(identifier: identifier, name: name, containerPath: container)
        }
        return nil
    }

    /// The scheme with its `<TestPlans>` block replaced by `<Testables>` holding `target` only.
    public static func scheme(_ xml: String, testing target: Target) -> String {
        guard let start = xml.range(of: "<TestPlans>"), let end = xml.range(of: "</TestPlans>", range: start.upperBound..<xml.endIndex) else {
            return xml
        }
        let block = """
            <Testables>
                     <TestableReference
                        skipped = "NO">
                        <BuildableReference
                           BuildableIdentifier = "primary"
                           BlueprintIdentifier = "\(target.identifier)"
                           BuildableName = "\(target.name).xctest"
                           BlueprintName = "\(target.name)"
                           ReferencedContainer = "\(target.containerPath)">
                        </BuildableReference>
                     </TestableReference>
                  </Testables>
            """
        return xml.replacingCharacters(in: start.lowerBound..<end.upperBound, with: block)
    }
}
