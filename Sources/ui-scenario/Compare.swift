import ArgumentParser
import Foundation
import ScenarioCore
import ScenarioReport

/// Runs `scenario` on `base` (a git ref, built from a plain copy of it) and then on this worktree as it
/// is now (uncommitted changes included), and writes `compare.html` next to both run folders:
/// `build/ui-reports/<scenario>-compare-<time>/{before, after, compare.html}`. The scenario file is the
/// one given, for both runs; a base without the app's ids fails at that step, which is the point.
func runCompare(scenario: URL, base: String, configuration: String?, destination: String?, keep: Int, video: VideoMode = .video) throws {
    let problems = try Scenario.load(from: scenario).problems()
    guard problems.isEmpty else {
        problems.forEach { print("\(scenario.lastPathComponent): \($0)") }
        throw ExitCode.failure
    }
    let fm = FileManager.default
    func trimmed(_ args: String...) throws -> String {
        try sh(args[0], Array(args.dropFirst())).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let root = URL(fileURLWithPath: try trimmed("git", "rev-parse", "--show-toplevel"))
    let sha = try trimmed("git", "-C", root.path, "rev-parse", "--verify", "\(base)^{commit}")

    // A plain copy (git archive), not `git worktree add`: it adds nothing to the user's worktree list, and
    // keeping it by commit lets the next compare against the same commit build incrementally.
    let compareRoot = root.appending(path: "build/ui-compare", directoryHint: .isDirectory)
    let baseDir = compareRoot.appending(path: String(sha.prefix(12)), directoryHint: .isDirectory)
    let done = baseDir.appending(path: ".archive-complete")
    if !fm.fileExists(atPath: done.path) {
        try? fm.removeItem(at: baseDir)
        try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try sh("sh", "-c", "git -C '\(root.path)' archive \(sha) | tar -x -C '\(baseDir.path)'")
        fm.createFile(atPath: done.path, contents: nil)
    }
    guard fm.fileExists(atPath: baseDir.appending(path: "codeScenarios/config.json").path) else {
        throw ValidationError("\(base) has no codeScenarios/config.json: compare needs a base that already has ui-scenario")
    }

    let reports = root.appending(path: "build/ui-reports", directoryHint: .isDirectory)
    let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
    let folder = reports.appending(path: "\(scenario.deletingPathExtension().lastPathComponent)-compare-\(stamp)", directoryHint: .isDirectory)

    print("before: \(base) (\(sha.prefix(7)))")
    let (_, beforeDir) = try runUI(
        scenario: scenario, inspectAfter: nil, configuration: configuration, destination: destination, keep: keep, video: video,
        root: baseDir, into: folder.appending(path: "before"))
    let head = try trimmed("git", "rev-parse", "--short", "HEAD")
    let dirty = !(try trimmed("git", "status", "--porcelain")).isEmpty
    print("after: this worktree (\(head)\(dirty ? " + uncommitted changes" : ""))")
    let (afterStatus, afterDir) = try runUI(
        scenario: scenario, inspectAfter: nil, configuration: configuration, destination: destination, keep: keep, video: video,
        root: nil, into: folder.appending(path: "after"))

    func side(_ dir: URL, _ label: String) -> CompareSide? {
        guard let record = try? JSONDecoder().decode(RunRecord.self, from: Data(contentsOf: dir.appending(path: "steps.json"))) else { return nil }
        let shots = Set(((try? fm.contentsOfDirectory(atPath: dir.appending(path: "shots").path)) ?? []).compactMap { Int($0.dropLast(4)) })
        return CompareSide(folder: dir.lastPathComponent, label: label, record: record, shots: shots,
                           hasVideo: fm.fileExists(atPath: dir.appending(path: "run.mp4").path))
    }
    guard let before = side(beforeDir, "\(base) (\(sha.prefix(7)))"), let after = side(afterDir, "\(head)\(dirty ? " + uncommitted" : "")") else {
        throw ValidationError("a run left no steps.json (the app may have failed to start): see \(folder.path)")
    }
    try compareHTML(before: before, after: after).write(to: folder.appending(path: "compare.html"), atomically: true, encoding: .utf8)

    for i in 0..<max(before.record.steps.count, after.record.steps.count) {
        let b = i < before.record.steps.count ? before.record.steps[i] : nil
        let a = i < after.record.steps.count ? after.record.steps[i] : nil
        func show(_ s: StepRecord?) -> String { s.map { $0.status == .passed ? "ok" : "FAIL" } ?? "-" }
        let name = (b ?? a).map { "\($0.action) \($0.target)" } ?? ""
        print(String(format: "%2d  %-4@ -> %-4@  %@", i + 1, show(b), show(a), name) + (show(b) == show(a) ? "" : "   <- differs"))
    }
    print("before: \(before.record.passed ? "PASSED" : "FAILED"), after: \(after.record.passed ? "PASSED" : "FAILED")")
    print("compare: \(folder.appending(path: "compare.html").path)")
    prune(reports, keep: keep)
    prune(compareRoot, keep: 1)  // a copy with its build is about 5 GB
    if afterStatus != 0 { throw ExitCode(65) }
}
