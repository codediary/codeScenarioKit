import ArgumentParser
import Foundation
import os
import ScenarioCore
import ScenarioReport

@main
struct UIScenario: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ui-scenario", abstract: "Run JSON UI scenarios against an app copy built from this worktree.",
        subcommands: [Run.self, Validate.self, Inspect.self, Actions.self])
}

extension VideoMode: EnumerableFlag {
    public static func name(for value: VideoMode) -> NameSpecification {
        switch value {
        case .video: .customLong("video")
        case .videoOnFail: .customLong("video-on-fail")
        case .noVideo: .customLong("no-video")
        }
    }

    public static func help(for value: VideoMode) -> ArgumentHelp? {
        switch value {
        case .video: "Record this run and keep the video, any result (default)."
        case .videoOnFail: "Record the run, keep the video only when a step fails."
        case .noVideo: "No recording. The report still has the step table and screenshots."
        }
    }
}

struct Validate: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Check scenario files without launching anything.")
    @Argument var files: [String]

    func run() throws {
        var failed = false
        for file in files {
            do {
                let scenario = try Scenario.load(from: URL(fileURLWithPath: file))
                let problems = scenario.problems(customActions: declaredActions(for: scenario))
                problems.forEach { print("\(file): \($0)") }
                failed = failed || !problems.isEmpty
            } catch {
                print("\(file): \(error)")
                failed = true
            }
        }
        if failed { throw ExitCode.failure }
        print("ok")
    }
}

struct Inspect: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Launch the sandboxed app and print its accessibility tree (ids, labels), to write selectors.",
        discussion: "Give a scenario and --after N to run its first N steps first, so the tree is of a later screen.")
    @Argument(help: "Scenario whose first steps run before the dump.") var scenario: String?
    @Option(help: "How many scenario steps to run before dumping.") var after = 0
    @Option(help: "Keep this many newest run folders in build/ui-reports; older ones are deleted.") var keep = 10
    @Option(help: "Build configuration. Default: the one the scheme's Test action uses.") var configuration: String?
    @Option(help: "xcodebuild destination; default My Mac for macos.") var destination: String?

    func run() throws {
        let url = scenario.map { URL(fileURLWithPath: $0).standardizedFileURL }
        let (status, dir) = try runUI(scenario: url, inspectAfter: after, configuration: configuration, destination: destination, keep: keep)
        prune(dir.deletingLastPathComponent(), keep: keep)
        let tree = try? String(contentsOf: dir.appending(path: "tree.txt"), encoding: .utf8)
        print(tree ?? "no tree in the result (the app may have failed to start): \(dir.path)")
        if status != 0 { throw ExitCode(status) }
    }
}

struct Run: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Build the app in this worktree and run one scenario, or every scenario with a tag.",
        discussion: "Examples: ui-scenario run codeScenarios/scenarios/mcp/add-stdio-server.scenario.json\n        ui-scenario run --tag smoke")
    @Argument(help: "Scenario file.") var scenario: String?
    @Option(help: "Run every scenario under codeScenarios/scenarios with this tag.") var tag: String?
    @Option(help: "With --tag: only the scenarios that run on this platform (macos or ios).") var platform: String?
    @Option(help: "Also run the scenario on this git ref (built from a copy of the ref in build/ui-compare) and write a side-by-side compare.html. The ref must already have ui-scenario set up.") var compare: String?
    @Option(help: "Keep this many newest run folders in build/ui-reports; older ones are deleted.") var keep = 10
    @Option(help: "Build configuration. Default: the one the scheme's Test action uses.") var configuration: String?
    @Option(help: "xcodebuild destination; default My Mac for macos.") var destination: String?
    @Flag var videoMode: VideoMode?
    @Flag(help: "Do not build: reuse the build already in build/ui-scenario. Only the scenario changed, not the app.") var noBuild = false

    func run() throws {
        let video = videoMode ?? .video
        if let compare {
            guard let scenario else { throw ValidationError("--compare needs one scenario file") }
            return try runCompare(
                scenario: URL(fileURLWithPath: scenario).standardizedFileURL, base: compare, configuration: configuration,
                destination: destination, keep: keep, video: video)
        }
        var files: [URL]
        if let scenario {
            files = [URL(fileURLWithPath: scenario).standardizedFileURL]
        } else if let tag {
            let root = URL(fileURLWithPath: try sh("git", "rev-parse", "--show-toplevel").trimmingCharacters(in: .whitespacesAndNewlines))
            let all = FileManager.default.enumerator(at: root.appending(path: "codeScenarios/scenarios"), includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.lastPathComponent.hasSuffix(".scenario.json") }.sorted { $0.path < $1.path } ?? []
            files = all.filter {
                guard let scenario = try? Scenario.load(from: $0) else { return false }
                return scenario.tags?.contains(tag) == true && (platform == nil || scenario.runPlatform == platform)
            }
            guard !files.isEmpty else { throw ValidationError("no scenario tagged \(tag)") }
        } else {
            throw ValidationError("give a scenario file or --tag")
        }
        var failed: [String] = []
        var reports: URL?
        defer { if let reports { prune(reports, keep: max(keep, files.count)) } }  // never prune this run's own folders
        for scenarioURL in files {
            let scenario = try Scenario.load(from: scenarioURL)
            let problems = scenario.problems(customActions: declaredActions(for: scenario))
            guard problems.isEmpty else {
                problems.forEach { print("\(scenarioURL.lastPathComponent): \($0)") }
                failed.append(scenarioURL.lastPathComponent)
                continue
            }
            let (status, dir) = try runUI(scenario: scenarioURL, inspectAfter: nil, configuration: configuration, destination: destination, keep: keep, video: video, skipBuild: noBuild)
            reports = dir.deletingLastPathComponent()
            printSteps(from: dir)
            print("report: \(dir.appending(path: "report.html").path)")
            if status != 0 { failed.append(scenarioURL.lastPathComponent) }
            else if !FileManager.default.fileExists(atPath: dir.appending(path: "steps.json").path) {
                // xcodebuild exits 0 when `-only-testing` matches no test, so a missing ScenarioTests class looks like a pass.
                print("FAILED: no scenario ran. Does the UI test target have `final class ScenarioTests: ScenarioTestCase {}`?")
                failed.append(scenarioURL.lastPathComponent)
            }
        }
        if files.count > 1 { print("\(files.count - failed.count)/\(files.count) passed" + (failed.isEmpty ? "" : "; failed: \(failed.joined(separator: ", "))")) }
        if !failed.isEmpty { throw ExitCode(65) }
    }

    func printSteps(from dir: URL) {
        guard let record = try? JSONDecoder().decode(RunRecord.self, from: Data(contentsOf: dir.appending(path: "steps.json")))
        else { return print("no steps.json in the result (the app may have failed to start)") }
        for step in record.steps {
            let mark = step.status == .passed ? "ok  " : "FAIL"
            print(String(format: "%@ %2d  %@ %@  %.1fs", mark, step.index, step.action, step.target, step.durationSeconds)
                + (step.error.map { "  -> \($0)" } ?? ""))
        }
        print("\(record.passed ? "PASSED" : "FAILED"): \(record.scenario) in \(String(format: "%.1f", record.durationSeconds))s")
    }
}

struct Actions: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List the custom actions the app declares in codeScenarios/config.json (and config.ios.json).",
        discussion: "A scenario step { \"action\": \"custom\", \"name\": ..., \"args\": {...}, \"expect\": ... } calls one of them.")

    func run() throws {
        let root = URL(fileURLWithPath: try sh("git", "rev-parse", "--show-toplevel").trimmingCharacters(in: .whitespacesAndNewlines))
        var any = false
        for file in ["config.json", "config.ios.json"] {
            guard let config = try? ScenarioConfig.load(from: root.appending(path: "codeScenarios/\(file)")),
                  let actions = config.customActions, !actions.isEmpty else { continue }
            any = true
            print("\(file) (\(config.platform)):")
            for action in actions.sorted(by: { $0.name < $1.name }) {
                print("  \(action.name)" + (action.summary.map { " - \($0)" } ?? ""))
                for (arg, type) in (action.args ?? [:]).sorted(by: { $0.key < $1.key }) { print("      \(arg): \(type)") }
                if let returns = action.returns { print("      returns: \(returns)") }
            }
        }
        if !any { print("no custom actions declared (add customActions to codeScenarios/config.json)") }
    }
}

/// The custom actions the app declares for the config this scenario runs with; nil = none declared, so nothing to check against.
func declaredActions(for scenario: Scenario) -> [CustomActionSpec]? {
    guard let root = try? sh("git", "rev-parse", "--show-toplevel").trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
    let file = scenario.runPlatform == "ios" ? "codeScenarios/config.ios.json" : "codeScenarios/config.json"
    return (try? ScenarioConfig.load(from: URL(fileURLWithPath: root).appending(path: file)))?.customActions
}

/// Held for the life of the process, so a multi-scenario run does not lock itself out.
nonisolated(unsafe) var lockFD: Int32 = -1

/// Builds `runUI` already did in this process, so a run of several scenarios builds each configuration once.
let builtKeys = OSAllocatedUnfairLock(initialState: Set<String>())

/// Builds the app copy and runs the UI test target once; returns xcodebuild's status and the run folder:
/// `build/ui-reports/<name>-<stamp>/{result.xcresult, steps.json, shots/<n>.png, tree.txt, report.html}`.
/// `inspectAfter` set = dump the accessibility tree after that many steps instead of running the whole scenario.
func runUI(scenario: URL?, inspectAfter: Int?, configuration: String?, destination: String?, keep: Int, video: VideoMode = .video, skipBuild: Bool = false,
             root rootOverride: URL? = nil, into runDir: URL? = nil) throws -> (Int32, URL) {
    guard keep >= 1 else { throw ValidationError("--keep must be 1 or more") }
    let record = inspectAfter == nil && video.records  // a tree dump needs no video
    let root = try rootOverride ?? URL(fileURLWithPath: sh("git", "rev-parse", "--show-toplevel").trimmingCharacters(in: .whitespacesAndNewlines))
    // An iOS-only scenario builds with config.ios.json (the phone app, the simulator); everything else with config.json.
    let loaded = try scenario.map { try Scenario.load(from: $0) }
    let missing = (loaded?.requiresEnv ?? []).filter { ProcessInfo.processInfo.environment[$0]?.isEmpty ?? true }
    guard missing.isEmpty else { throw ValidationError("missing environment variable\(missing.count > 1 ? "s" : ""): \(missing.joined(separator: ", "))") }
    let iOSOnly = loaded?.runPlatform == "ios"
    let config = try ScenarioConfig.load(from: root.appending(path: iOSOnly ? "codeScenarios/config.ios.json" : "codeScenarios/config.json"))
    guard let destination = destination ?? config.destination ?? (config.platform == "macos" ? "platform=macOS" : nil) else {
        throw ValidationError("--destination is required for platform \(config.platform)")
    }
    // One UI run at a time: a macOS run owns the mouse and keyboard.
    if lockFD < 0 {
        lockFD = open("/tmp/ui-scenario.lock", O_CREAT | O_RDWR, 0o644)
        let hint = "If no UI test is running, remove the lock file and run again: sudo rm /tmp/ui-scenario.lock"
        guard lockFD >= 0 else {
            throw ValidationError("cannot open /tmp/ui-scenario.lock (\(String(cString: strerror(errno)))), usually because another user created it. \(hint)")
        }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            throw ValidationError("busy: another ui-scenario run is in progress. \(hint)")
        }
    }

    // Opt-in (`"sandboxed": true`) for a Mac app: a copy's preferences domain is its bundle id, not the temp home, so it
    // outlives a run (saved MCP servers would pile up and start on the next launch). Wipe it first. Without an id
    // override the copy would share, and this would wipe, the real app's preferences, so refuse. By default the copy
    // keeps the app's bundle id, so push, iCloud and a backend that knows the id keep working. An iOS app lives in the
    // simulator, never in the Mac's preferences, and keeps its real bundle id: an override would also rename its
    // app extensions, which must keep the app's id as a prefix.
    if config.platform == "macos", config.sandboxed == true {
        guard let bundleID = config.buildSettings?["PRODUCT_BUNDLE_IDENTIFIER"], bundleID.hasSuffix(".scenario") else {
            throw ValidationError("config.json \"sandboxed\": true needs buildSettings PRODUCT_BUNDLE_IDENTIFIER ending in .scenario: a sandboxed run must not use the app's real bundle id")
        }
        _ = try? sh("defaults", "delete", bundleID)
    }

    let project = try config.project ?? FileManager.default.contentsOfDirectory(atPath: root.path)
        .first { $0.hasSuffix(".xcodeproj") } ?? { throw ValidationError("no .xcodeproj in \(root.path)") }()
    let name = scenario?.deletingPathExtension().lastPathComponent ?? "inspect"
    let dir: URL
    if let runDir {
        dir = runDir
    } else {
        let reports = root.appending(path: "build/ui-reports", directoryHint: .isDirectory)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        dir = reports.appending(path: "\(name)-\(stamp)", directoryHint: .isDirectory)
    }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let result = dir.appending(path: "result.xcresult")

    // Every run, with or without video, uses the same private copy of the scheme (xcuserdata is not in git), so normal
    // Xcode runs and the shared scheme stay as they are. Using one copy for both modes keeps the build the same:
    // switching video on or off must not recompile the app.
    let scheme = try scenarioScheme(of: config.scheme, uiTestTarget: config.uiTestTarget, project: root.appending(path: project), recording: record)

    var common = (config.workspace.map { ["-workspace", $0] } ?? ["-project", project]) + [
        "-scheme", scheme,
        "-destination", destination, "-derivedDataPath", root.appending(path: "build/ui-scenario").path,
    ]
    // Without -configuration xcodebuild builds what the scheme's Test action names (e.g. Debug-Dev). A fixed default here
    // would override the scheme and could point the app at another server.
    if let configuration { common += ["-configuration", configuration] }
    common += (config.buildSettings ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
    // Turns on ScenarioHooks (custom actions) in this copy, whatever the configuration: a Release scenario run needs it too.
    // The copy has its own bundle id and is never shipped; a normal Release build never gets this flag.
    common.append("SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SCENARIO_HOOKS")
    let args = ["xcodebuild", "test-without-building"] + common + ["-only-testing:\(config.uiTestTarget)/ScenarioTests", "-resultBundlePath", result.path]
    var env = ProcessInfo.processInfo.environment
    // `${ENV:SCENARIO_X}` in a scenario reads SCENARIO_X from the environment ui-scenario runs in (xcodebuild only passes TEST_RUNNER_ ones on).
    for (key, value) in env where key.hasPrefix("SCENARIO_") { env["TEST_RUNNER_" + key] = value }
    if let scenario {
        env["TEST_RUNNER_SCENARIO_FILE"] = scenario.path
        // The expanded scenario, not the file's text: the runner cannot read the fragments an `include` step names.
        env["TEST_RUNNER_SCENARIO_JSON"] = try loaded.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) } ?? String(contentsOf: scenario, encoding: .utf8)
    }
    if let inspectAfter { env["TEST_RUNNER_SCENARIO_INSPECT"] = String(inspectAfter) }
    print("building and running \(name) ...")
    // The runner reports each step here; xcodebuild shows nothing while the scenario runs.
    if let port = StepProgress.listen(onStep: { step in print(BuildProgress.prefix + "Step " + step); fflush(stdout) }) {
        env["TEST_RUNNER_" + StepProgress.portKey] = String(port)
    }
    // Build once per distinct build (a tag run reuses it): a scenario only differs by the TEST_RUNNER_ env, so it needs no rebuild.
    let buildKey = common.joined(separator: "\u{0}")
    if skipBuild {
        // `build-for-testing` leaves an .xctestrun here; without one there is nothing to run.
        let products = root.appending(path: "build/ui-scenario/Build/Products")
        let built = (try? FileManager.default.contentsOfDirectory(atPath: products.path))?.contains { $0.hasSuffix(".xctestrun") } == true
        guard built else { throw ValidationError("--no-build: no earlier build in build/ui-scenario; run once without it") }
    } else if !builtKeys.withLock({ $0.contains(buildKey) }) {
        let built = try stream(["xcodebuild", "build-for-testing"] + common, in: root, env: env) { line in
            line.contains("error:") ? line : BuildProgress.line(from: line)
        }
        guard built == 0 else { return (built, dir) }
        builtKeys.withLock { _ = $0.insert(buildKey) }
    }
    var automationOff = false
    let status = try stream(args, in: root, env: env) { line in
        automationOff = automationOff || line.contains("enabling automation mode")
        if line.contains("error:") || line.contains("Test Case") && line.contains("'") { return line }
        return BuildProgress.line(from: line)  // the latest one shows in the app as what is happening now
    }
    if automationOff {
        // Xcode's own prompt times out when nobody is there to answer it.
        print("""
            Automation Mode could not be enabled. Enable it once (asks for your admin password):
              sudo automationmodetool enable-automationmode-without-authentication
            """)
    }
    collect(result, into: dir, deviceScreen: config.platform == "ios", keepVideo: video.keepsVideo(passed: status == 0))
    // A pass has no use for the .xcresult (it holds the raw whole-display video); a failure keeps it to dig in.
    if status == 0 { try? FileManager.default.removeItem(at: result) }
    return (status, dir)
}

/// Deletes all but the `keep` newest entries (run folders, old .xcresult bundles) in the reports folder.
func prune(_ reports: URL, keep: Int) {
    let fm = FileManager.default
    let entries = (try? fm.contentsOfDirectory(at: reports, includingPropertiesForKeys: [.creationDateKey])) ?? []
    let dated = entries.map { ($0, (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
    for (url, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(keep) { try? fm.removeItem(at: url) }
}

/// Writes `<scheme>-scenario` for this user and returns its name. `recording` turns screen recording on (kept on a pass).
///
/// The copy lists only the UI test target, in both modes:
/// - With a test plan, a passing test's video is dropped whatever the TestAction says, so the plan cannot be used.
/// - The plan's other test targets (unit tests) are not built: a scenario run never uses them.
/// - The plan's options (code coverage, environment variables etc.) are not carried over. Coverage stays off in both
///   modes, so its compiler flags never change between runs.
func scenarioScheme(of scheme: String, uiTestTarget: String, project: URL, recording: Bool) throws -> String {
    let shared = project.appending(path: "xcshareddata/xcschemes/\(scheme).xcscheme")
    var xml = try String(contentsOf: shared, encoding: .utf8)
    guard xml.contains("<TestAction") else { throw ValidationError("no TestAction in \(shared.path)") }
    if recording {
        xml = xml.replacingOccurrences(
            of: "<TestAction", with: "<TestAction\n      preferredScreenCaptureFormat = \"screenRecording\"\n      systemAttachmentLifetime = \"keepAlways\"")
    }
    let dir = project.appending(path: "xcuserdata/\(NSUserName()).xcuserdatad/xcschemes")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if let plan = RecordingPlan.defaultPlan(inScheme: xml) {
        let file = project.deletingLastPathComponent().appending(path: plan)
        guard let target = RecordingPlan.target(named: uiTestTarget, inPlan: try Data(contentsOf: file)) else {
            throw ValidationError("\(uiTestTarget) is not in \(file.path), the default test plan of \(scheme)")
        }
        xml = RecordingPlan.scheme(xml, testing: target)
    }
    try xml.write(to: dir.appending(path: "\(scheme)-scenario.xcscheme"), atomically: true, encoding: .utf8)
    return "\(scheme)-scenario"
}

/// Exports the attachments of an .xcresult into the run folder under fixed names, and writes report.html.
func collect(_ result: URL, into dir: URL, deviceScreen: Bool = false, keepVideo: Bool = true) {
    let fm = FileManager.default
    let raw = dir.appending(path: "raw")
    defer { try? fm.removeItem(at: raw) }
    _ = try? sh("xcrun", "xcresulttool", "export", "attachments", "--path", result.path, "--output-path", raw.path)
    guard let manifest = try? JSONSerialization.jsonObject(with: Data(contentsOf: raw.appending(path: "manifest.json"))) as? [[String: Any]] else { return }
    try? fm.createDirectory(at: dir.appending(path: "shots"), withIntermediateDirectories: true)
    var shots = Set<Int>()
    var video: URL?
    for item in manifest.flatMap({ $0["attachments"] as? [[String: Any]] ?? [] }) {
        guard let human = item["suggestedHumanReadableName"] as? String, let file = item["exportedFileName"] as? String else { continue }
        let from = raw.appending(path: file)
        if human.hasPrefix("steps") {
            try? fm.copyItem(at: from, to: dir.appending(path: "steps.json"))
        } else if human.hasPrefix("Screen Recording") {
            video = from
        } else if human.hasPrefix("tree") {
            try? fm.copyItem(at: from, to: dir.appending(path: "tree.txt"))
        } else if human.hasPrefix("shot-"), let n = Int(human.dropFirst(5).prefix { $0.isNumber }) {
            try? fm.copyItem(at: from, to: dir.appending(path: "shots/\(n).png"))
            shots.insert(n)
        }
    }
    let record = try? JSONDecoder().decode(RunRecord.self, from: Data(contentsOf: dir.appending(path: "steps.json")))
    var hasVideo = false
    // Not kept (--video-on-fail on a pass): the recording stays in the .xcresult, which a pass drops.
    if keepVideo, let video, deviceScreen {
        // An iPhone recording is the app's own screen already: nothing to crop.
        do {
            try blocking { try await shrinkVideo(video, to: dir.appending(path: "run.mp4"), touches: record?.videoTouches ?? [], screen: record?.region) }
            hasVideo = true
        } catch { print("video not shrunk, so not kept: \(error)") }
    } else if keepVideo, let video, let region = record?.region {
        do {
            try blocking { try await cropVideo(video, to: dir.appending(path: "run.mp4"), region: region, touches: record?.videoTouches ?? []) }
            hasVideo = true
        } catch { print("video not cropped, so not kept (it shows the whole display): \(error)") }
    }
    if let record {
        try? reportHTML(record, shots: shots, hasVideo: hasVideo).write(to: dir.appending(path: "report.html"), atomically: true, encoding: .utf8)
    }
}

/// Runs a command and returns its output; throws on a non-zero exit.
@discardableResult
func sh(_ args: String...) throws -> String { try sh(args) }

@discardableResult
func sh(_ first: String, _ rest: [String]) throws -> String { try sh([first] + rest) }

@discardableResult
func sh(_ args: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = args
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    guard process.terminationStatus == 0 else { throw ValidationError("\(args.joined(separator: " ")) failed: \(text)") }
    return text
}

/// The child `stream` is running, so a signal to this process can stop it too.
let runningChild = OSAllocatedUnfairLock<Process?>(initialState: nil)
nonisolated(unsafe) var signalSources: [DispatchSourceSignal] = []
/// Claimed by the first SIGINT or SIGTERM. A second signal does nothing, and `stream` exits as soon as
/// its child ends, so no later scenario of a tag run starts while the shutdown is still being done.
let stopping = OneShot()

/// Without this, stopping `ui-scenario` (the app's Stop button, `kill`) leaves xcodebuild and the app
/// copy running, holding the mouse and keyboard. On SIGINT or SIGTERM: ask the child to stop as Ctrl-C
/// would (it tears the test run down itself), terminate it after 5 s and kill it after 2 s more, then
/// exit 130. Installed once.
func forwardSignalsToChild() {
    guard signalSources.isEmpty else { return }
    for number in [SIGINT, SIGTERM] {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler {
            guard stopping.claim() else { return }
            if let child = runningChild.withLock({ $0 }), child.isRunning {
                child.interrupt()
                func wait(_ seconds: Double) {
                    let deadline = Date().addingTimeInterval(seconds)
                    while child.isRunning, Date() < deadline { usleep(100_000) }
                }
                wait(5)
                if child.isRunning { child.terminate(); wait(2) }
                if child.isRunning { kill(child.processIdentifier, SIGKILL) }
            }
            exit(130)
        }
        source.resume()
        signalSources.append(source)
    }
}

/// Runs a command and prints what `show` returns for each output line (nil hides it). Returns the exit status.
func stream(_ args: [String], in directory: URL, env: [String: String], show: (String) -> String?) throws -> Int32 {
    forwardSignalsToChild()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = args
    process.currentDirectoryURL = directory
    process.environment = env
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    runningChild.withLock { $0 = process }
    defer { runningChild.withLock { $0 = nil } }
    var buffer = Data()
    while true {
        let chunk = pipe.fileHandleForReading.availableData
        if chunk.isEmpty { break }
        buffer.append(chunk)
        while let newline = buffer.firstIndex(of: 10) {
            let line = String(decoding: buffer[..<newline], as: UTF8.self)
            buffer.removeSubrange(...newline)
            if let shown = show(line) { print(shown) }
        }
    }
    process.waitUntilExit()
    if stopping.isClaimed { exit(130) }
    return process.terminationStatus
}
