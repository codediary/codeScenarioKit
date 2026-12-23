import Foundation
import ScenarioCore
import ScenarioReport
import XCTest
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Runs one JSON scenario. An app's UI test target subclasses it with an empty body:
///
///     final class ScenarioTests: ScenarioTestCase {}
///
/// The scenario path comes from `SCENARIO_FILE` (pass it as `TEST_RUNNER_SCENARIO_FILE` to
/// xcodebuild). Without it the test is skipped, so a plain run of the test target stays green.
///
/// With `SCENARIO_INSPECT=<n>` it instead runs the first n steps of the scenario (none if no
/// `SCENARIO_FILE`) and attaches the accessibility tree as `tree.txt`, so an agent can find ids.
///
/// The app starts in sandbox mode: `-uiTestSandbox` plus `CFFIXED_USER_HOME` pointing at a fresh
/// temp folder that is deleted afterwards, so a scenario never touches the user's data and needs
/// no clean-up steps.
open class ScenarioTestCase: XCTestCase {
    /// The base class itself is not a test; only the app's subclass is.
    open override class var defaultTestSuite: XCTestSuite {
        self == ScenarioTestCase.self ? XCTestSuite(name: "ScenarioTestCase") : super.defaultTestSuite
    }

    private var home: URL?
    /// Where the app's custom-action listener is, when the scenario has a custom step.
    private var hooks: (port: UInt16, token: String)?
    /// Every tap or click so far, and the clock they count from: the video draws a circle at each.
    private var touches: [Touch] = []
    private var runStart = Date()

    @MainActor
    public func testRunScenario() throws {
        let env = ProcessInfo.processInfo.environment
        let inspect = env["SCENARIO_INSPECT"].map { Int($0) ?? 0 }
        guard env["SCENARIO_FILE"] != nil || env["SCENARIO_JSON"] != nil || inspect != nil else { throw XCTSkip("SCENARIO_FILE is not set") }
        continueAfterFailure = false
        var scenario = Scenario(name: "inspect", steps: [])
        // SCENARIO_JSON is the file's text: on a real iPhone the test runner cannot read the Mac's path.
        let loaded = try env["SCENARIO_JSON"].map(Scenario.load(json:)) ?? env["SCENARIO_FILE"].map { try Scenario.load(from: URL(fileURLWithPath: $0)) }
        if let loaded {
            scenario = loaded
            if let inspect {
                scenario.steps = Array(scenario.steps.prefix(inspect))
            } else {
                let problems = scenario.problems()
                XCTAssertTrue(problems.isEmpty, "Invalid scenario: " + problems.joined(separator: "; "))
            }
        }
        try launchAndRun(scenario, inspect: inspect != nil)
    }

    @MainActor
    private func launchAndRun(_ scenario: Scenario, inspect: Bool) throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "scenario-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        self.home = home
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }

        let testBegan = Date()
        let shots = ProcessInfo.processInfo.environment["SCENARIO_SHOTS"] != "0"
        // `bundleId`: drive another installed app (e.g. Settings) instead of the app under test.
        let app = scenario.bundleId.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        #if os(macOS)
        // Since macOS 27.3 saved window state lives outside the temp home, so a run would reopen the last run's windows
        // (or none). The pair goes first: after the valueless -uiTestSandbox, the key would be read as its value.
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-uiTestSandbox"]
        app.launchEnvironment["CFFIXED_USER_HOME"] = home.resolvingSymlinksInPath().path
        #endif
        // A scenario with custom steps tells the app where to listen: a free loopback port and a secret for this run.
        if scenario.steps.contains(where: { $0.action == .custom }) {
            let port = try HooksClient.freePort()
            let token = UUID().uuidString
            app.launchEnvironment[HooksWire.portKey] = String(port)
            app.launchEnvironment[HooksWire.tokenKey] = token
            hooks = (port, token)
        }
        app.launch()

        let start = Date()
        runStart = start
        touches = []
        var records: [StepRecord] = []
        var failure: String?
        var windows: CGRect?  // union of the app's windows, to crop the screen recording to the app
        // Step 0: the app has to say it is sandboxed, or the run stops before it can touch anything.
        // (macOS only: the iOS simulator gives every run its own app container.)
        #if os(macOS)
        let sandboxed = app.descendants(matching: .any)["app.sandbox"].waitForExistence(timeout: 15)
        #else
        let sandboxed = true
        #endif
        if !sandboxed {
            failure = "Step 0: app did not report sandbox on (id app.sandbox); is the build older than -uiTestSandbox?"
            attach(windowShot(of: app), named: "shot-0")
        }
        var guardHeld: [Int: Bool] = [:]  // IncludeGuard id -> did its `unless` hold
        for (i, step) in (failure == nil ? scenario.steps : []).enumerated() {
            let began = Date()
            var error: String?
            var skipped = false
            if let port = ProcessInfo.processInfo.environment[StepProgress.portKey].flatMap({ UInt16($0) }) {
                StepProgress.send("\(i + 1)/\(scenario.steps.count) \(step.action.rawValue) \(step.target)", port: port)
            }
            XCTContext.runActivity(named: "\(i + 1). \(step.action.rawValue) \(step.target)") { _ in
                do {
                    // An include's `unless` is checked once, at its first step; when it holds, all its steps are skipped.
                    let guarded = (step.includeGuards ?? []).contains { g in
                        if let held = guardHeld[g.id] { return held }
                        let held = (try? run(g.unless.step, in: app, vars: scenario.vars ?? [:])) != nil
                        guardHeld[g.id] = held
                        return held
                    }
                    // `unless` holds: the step's work is already done, so it is skipped and counts as passed.
                    if guarded {
                        skipped = true
                    } else if let condition = step.unless, (try? run(condition.step, in: app, vars: scenario.vars ?? [:])) != nil {
                        skipped = true
                    } else {
                        try run(step, in: app, vars: scenario.vars ?? [:])
                    }
                } catch let e { error = "\(e)" }
            }
            records.append(StepRecord(
                index: i + 1, action: step.action.rawValue, target: skipped ? "\(step.target) (skipped)" : step.target,
                status: error == nil ? .passed : .failed,
                startOffset: began.timeIntervalSince(start), durationSeconds: Date().timeIntervalSince(began), error: error))
            // The picture after each step, pass or fail: the report shows what the screen looked like.
            // SCENARIO_SHOTS=0 skips the passing steps' pictures (a window capture each): the run is faster, the report has no images for them.
            if shots || error != nil || step.action == .screenshot { attach(windowShot(of: app), named: "shot-\(i + 1)") }
            windows = union(windows, of: app)
            if let error {
                failure = "Step \(i + 1) (\(step.action.rawValue) \(step.target)): \(error)"
                attach(app.debugDescription, named: "element-tree")
                break
            }
        }
        if inspect, let snapshot = try? app.snapshot() { attach(dump(snapshot), named: "tree.txt") }
        windows = union(windows, of: app)
        var region: Region?
        #if os(macOS)
        if let w = windows, let screen = NSScreen.screens.first?.frame.size {
            region = Region(x: w.minX, y: w.minY, width: w.width, height: w.height, screenWidth: screen.width, screenHeight: screen.height)
        }
        #else
        // The recording is the whole device screen; the app's frame is that screen in points.
        let screen = app.frame
        if !screen.isEmpty {
            region = Region(x: 0, y: 0, width: screen.width, height: screen.height, screenWidth: screen.width, screenHeight: screen.height)
        }
        #endif
        let record = RunRecord(
            scenario: scenario.name, passed: failure == nil, bundleID: nil,
            durationSeconds: Date().timeIntervalSince(start), steps: records, region: region,
            launchSeconds: start.timeIntervalSince(testBegan), touches: touches,
            device: deviceName(), os: osName())
        if let data = try? JSONEncoder().encode(record) {
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            attachment.name = "steps.json"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        if let failure { XCTFail(failure) }
    }

    private func deviceName() -> String {
        let env = ProcessInfo.processInfo.environment
        #if os(macOS)
        return env["SIMULATOR_DEVICE_NAME"] ?? "Mac"
        #else
        return env["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.name
        #endif
    }

    private func osName() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let version = "\(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
        #if os(macOS)
        return "macOS " + version
        #elseif os(iOS)
        return (UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS " : "iOS ") + version
        #else
        return version
        #endif
    }

    /// One line per element: id, label, value, and a flag when disabled. Only elements with
    /// something to select by are listed; containers without id or text just add depth.
    private func dump(_ element: XCUIElementSnapshot, depth: Int = 0) -> String {
        let value = (element.value as? String) ?? ""
        let named = !element.identifier.isEmpty || !element.label.isEmpty || !value.isEmpty
        var out = ""
        var childDepth = depth
        if named {
            out = String(repeating: "  ", count: depth) + "-"
            if !element.identifier.isEmpty { out += " id=\(element.identifier)" }
            if !element.label.isEmpty { out += " label=\"\(element.label)\"" }
            if !value.isEmpty, value != element.label { out += " value=\"\(value)\"" }
            if !element.isEnabled { out += " disabled" }
            out += "\n"
            childDepth += 1
        }
        return out + element.children.filter { $0.elementType != .menuBar }.map { dump($0, depth: childDepth) }.joined()
    }

    private struct StepFailure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    @MainActor
    private func run(_ step: Step, in app: XCUIApplication, vars: [String: String]) throws {
        let timeout = step.timeout ?? 5
        if step.action == .key {
            app.typeKey(step.key ?? "", modifierFlags: flags(step.modifiers))
            return
        }
        if step.action == .pause {
            Thread.sleep(forTimeInterval: step.seconds ?? 0)
            return
        }
        if step.action == .relaunch {
            app.terminate()
            app.launch()
            // macOS: the app has to say it is sandboxed again before the next step touches anything.
            #if os(macOS)
            try require(app.descendants(matching: .any)["app.sandbox"], timeout: 15)
            #endif
            return
        }
        if step.action == .screenshot { return }  // the picture after every step is the shot; the loop keeps this one
        if step.action == .scroll {
            let target = step.hasSelector ? try element(for: step, in: app, vars: vars) : nil
            // The app element has no hit point on macOS: without a selector the front window is scrolled.
            let area = target ?? app.windows.firstMatch
            try require(area, timeout: timeout)
            scroll(area, direction: step.direction ?? "")
            return
        }
        if step.action == .custom {
            guard let hooks else { throw StepFailure("custom step but no hooks endpoint was set up") }
            try runCustomStep(step, vars: vars, port: hooks.port, token: hooks.token, timeout: timeout)
            return
        }
        if step.action == .type, step.focused == true {
            app.typeText(try Variables.resolve(step.text ?? "", vars: vars))
            return
        }
        let element = try element(for: step, in: app, vars: vars)
        switch step.action {
        case .tap:
            let found = try resolve(element, for: step, in: app, vars: vars, timeout: timeout)
            let spot = tapSpot(of: found.type)
            touched(found.frame, at: spot)
            press(found.element, at: spot)
        case .longPress:
            let found = try resolve(element, for: step, in: app, vars: vars, timeout: timeout)
            let element = found.element
            touched(found.frame)
            #if os(macOS)
            element.rightClick()
            #else
            element.press(forDuration: 1)
            #endif
        case .rightClick:
            #if os(macOS)
            let found = try resolve(element, for: step, in: app, vars: vars, timeout: timeout)
            touched(found.frame)
            found.element.rightClick()
            #else
            throw StepFailure("rightClick is macOS only; use longPress")
            #endif
        case .hover:
            #if os(macOS)
            let found = try resolve(element, for: step, in: app, vars: vars, timeout: timeout)
            found.element.hover()
            #else
            throw StepFailure("hover is macOS only")
            #endif
        case .dragAndDrop:
            let found = try resolve(element, for: step, in: app, vars: vars, timeout: timeout)
            guard let to = step.to else { throw StepFailure("no drop target") }
            let target = try self.element(for: to.step, in: app, vars: vars)
            try require(target, timeout: timeout)
            touched(found.frame)
            found.element.press(forDuration: 0.5, thenDragTo: target)
        case .doubleTap:
            let found = try resolve(element, for: step, in: app, vars: vars, timeout: timeout)
            touched(found.frame)
            #if os(macOS)
            found.element.doubleClick()
            #else
            found.element.doubleTap()
            #endif
        case .scrollTo:
            for _ in 0..<15 where !(element.exists && element.isHittable) {
                #if os(macOS)
                app.scroll(byDeltaX: 0, deltaY: -200)
                #else
                app.swipeUp()
                #endif
            }
            try require(element, timeout: timeout)
        case .type:
            let (element, value, frame, _) = try resolve(element, for: step, in: app, vars: vars, timeout: timeout)
            let deletes = step.clear == true ? clearKeys(element, frame: frame, holding: value, in: app) : ""
            if deletes.isEmpty { try focus(element, frame: frame, in: app) }
            // One typeText for the deletes and the text: each call searches for the element again.
            element.typeText(deletes + (try Variables.resolve(step.text ?? "", vars: vars)))
        case .paste:
            let (element, value, frame, _) = try resolve(element, for: step, in: app, vars: vars, timeout: timeout)
            let deletes = step.clear == true ? clearKeys(element, frame: frame, holding: value, in: app) : ""
            if !deletes.isEmpty { element.typeText(deletes) }
            try paste(try Variables.resolve(step.text ?? "", vars: vars), into: element, frame: frame, in: app, focused: !deletes.isEmpty)
        case .wait, .assertExists:
            try require(element, timeout: timeout)
        case .back:
            #if os(iOS)
            for _ in 0..<6 where !element.waitForExistence(timeout: 1) {
                // The system back button, in a nav bar or (iPad, split layouts) a toolbar, has this id.
                let back = app.descendants(matching: .any).matching(identifier: "BackButton").firstMatch
                guard back.exists else { break }
                touched(back.frame)
                back.tap()
            }
            #endif
            try require(element, timeout: timeout)
        case .assertNotExists:
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
            if XCTWaiter().wait(for: [gone], timeout: timeout) != .completed { throw StepFailure("still on screen after \(timeout)s") }
        case .assertText:
            let snap = try snapshot(of: element, timeout: timeout)
            let expected = try Variables.resolve(step.text ?? "", vars: vars)
            let actual = [snap.label, snap.title, snap.value as? String].compactMap { $0 }
            if !actual.contains(expected) { throw StepFailure("text is \(actual), expected \(expected)") }
        case .assertTextContains:
            let snap = try snapshot(of: element, timeout: timeout)
            let expected = try Variables.resolve(step.text ?? "", vars: vars)
            let actual = [snap.label, snap.title, snap.value as? String].compactMap { $0 }
            if !actual.contains(where: { $0.contains(expected) }) { throw StepFailure("text is \(actual), expected it to contain \(expected)") }
        case .assertCount:
            let query = try matches(for: step, in: app, vars: vars)
            let expected = step.count ?? 0
            let deadline = Date().addingTimeInterval(timeout)
            while query.count != expected, Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
            if query.count != expected { throw StepFailure("\(query.count) elements match, expected \(expected)") }
        case .assertValue:
            let snap = try snapshot(of: element, timeout: timeout)
            let expected = try Variables.resolve(step.text ?? "", vars: vars)
            let actual = (snap.value as? String) ?? ""
            if actual != expected { throw StepFailure("value is \(actual), expected \(expected)") }
        case .assertFocused:
            try require(element, timeout: timeout)
            if (element.value(forKey: "hasKeyboardFocus") as? Bool) != true { throw StepFailure("element has no keyboard focus") }
        case .assertNotText:
            let snap = try snapshot(of: element, timeout: timeout)
            let unwanted = try Variables.resolve(step.text ?? "", vars: vars)
            if [snap.label, snap.value as? String].contains(unwanted) { throw StepFailure("text is still \(unwanted)") }
        case .assertEnabled, .assertDisabled:
            let snap = try snapshot(of: element, timeout: timeout)
            if snap.isEnabled != (step.action == .assertEnabled) {
                throw StepFailure("isEnabled is \(snap.isEnabled)")
            }
        case .include:
            throw StepFailure("include was not expanded")
        case .key, .custom, .pause, .scroll, .relaunch, .screenshot:
            break  // handled above: they have no element
        }
    }

    @MainActor
    private func element(for step: Step, in app: XCUIApplication, vars: [String: String], type: XCUIElement.ElementType = .any) throws -> XCUIElement {
        let query = try matches(for: step, in: app, vars: vars, type: type)
        return step.index.map { query.element(boundBy: $0) } ?? query.firstMatch
    }

    @MainActor
    private func matches(for step: Step, in app: XCUIApplication, vars: [String: String], type: XCUIElement.ElementType = .any) throws -> XCUIElementQuery {
        let all = app.descendants(matching: type)
        let query: XCUIElementQuery
        if let id = step.id {
            query = all.matching(identifier: try Variables.resolve(id, vars: vars))
        } else if let prefix = step.idPrefix {
            query = all.matching(NSPredicate(format: "identifier BEGINSWITH %@", try Variables.resolve(prefix, vars: vars)))
        } else if let label = step.label {
            let text = try Variables.resolve(label, vars: vars)
            // Visible text sits in the label, the title or the value, depending on the element type.
            query = all.matching(NSPredicate(format: "label == %@ OR title == %@ OR value == %@", text, text, text))
        } else if let prefix = step.labelPrefix {
            let text = try Variables.resolve(prefix, vars: vars)
            query = all.matching(NSPredicate(format: "label BEGINSWITH %@ OR title BEGINSWITH %@", text, text))
        } else {
            throw StepFailure("no selector")
        }
        return query
    }

    /// `down` shows what is further down: the finger (iOS) swipes up, the wheel (macOS) turns down.
    @MainActor
    private func scroll(_ element: XCUIElement, direction: String) {
        #if os(macOS)
        let delta: (CGFloat, CGFloat) = switch direction {
        case "up": (0, 200)
        case "down": (0, -200)
        case "left": (200, 0)
        default: (-200, 0)
        }
        element.scroll(byDeltaX: delta.0, deltaY: delta.1)
        #else
        switch direction {
        case "up": element.swipeDown()
        case "down": element.swipeUp()
        case "left": element.swipeRight()
        default: element.swipeLeft()
        }
        #endif
    }

    /// Waits for the step's element, then returns it found among its own type, with its value and frame as they were then. Every tap or typeText
    /// searches for the element again, a few times over, and a search among one type is far faster than among all of them (0.5 s
    /// against 4.5 s on a busy screen). The first match of the type is the same element: it was the first match of all. An `index` counts
    /// among all types, so that step keeps its query.
    @MainActor
    private func resolve(_ element: XCUIElement, for step: Step, in app: XCUIApplication, vars: [String: String], timeout: Double) throws -> (element: XCUIElement, value: String?, frame: CGRect, type: XCUIElement.ElementType) {
        let deadline = Date().addingTimeInterval(timeout)
        var found = try? element.snapshot()
        while found == nil, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            found = try? element.snapshot()
        }
        guard let found else { throw StepFailure("not found after \(timeout)s") }
        let value = found.value as? String
        guard step.index == nil, found.elementType != .any else { return (element, value, found.frame, found.elementType) }
        return (try self.element(for: step, in: app, vars: vars, type: found.elementType), value, found.frame, found.elementType)
    }

    /// Waits for `element`, then returns one snapshot of it. Its label, title, value and enabled state come from that one search of the
    /// app's tree; read off the element they would each search again (a few seconds each when the keyboard is up).
    @MainActor
    private func snapshot(of element: XCUIElement, timeout: Double) throws -> XCUIElementSnapshot {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let snap = try? element.snapshot() { return snap }
            guard Date() < deadline else { throw StepFailure("not found after \(timeout)s") }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    @MainActor
    private func require(_ element: XCUIElement, timeout: Double) throws {
        if !element.waitForExistence(timeout: timeout) { throw StepFailure("not found after \(timeout)s") }
    }

    /// Where to tap an element of `type` (from the snapshot: reading it off the element would search again). A form switch's element spans its whole row and the label does not flip it, so aim at the switch, at the trailing end.
    @MainActor
    private func tapSpot(of type: XCUIElement.ElementType) -> CGVector {
        #if os(iOS)
        if type == .switch { return CGVector(dx: 0.9, dy: 0.5) }
        #endif
        return CGVector(dx: 0.5, dy: 0.5)
    }

    @MainActor
    private func press(_ element: XCUIElement, at spot: CGVector = CGVector(dx: 0.5, dy: 0.5)) {
        #if os(macOS)
        element.click()
        #else
        if spot.dx == 0.5 && spot.dy == 0.5 { element.tap() } else { element.coordinate(withNormalizedOffset: spot).tap() }
        #endif
    }

    /// Notes a tap at `spot` (normalized, like `coordinate(withNormalizedOffset:)`) of `frame`, just before it is made. XCUITest gives
    /// no event for the tap itself, so the time is when it was asked for: the circle in the video may show a moment early.
    private func touched(_ frame: CGRect, at spot: CGVector = CGVector(dx: 0.5, dy: 0.5)) {
        guard !frame.isEmpty else { return }
        touches.append(Touch(x: frame.minX + frame.width * spot.dx, y: frame.minY + frame.height * spot.dy, offset: Date().timeIntervalSince(runStart)))
    }

    /// Taps `element` until it has keyboard focus: centre first, then near each end (`preferred` first when given). `typeText` aborts the
    /// whole test when nothing has focus ("Neither element nor any descendant has keyboard focus"), which a slow simulator hits when
    /// a tap lands before the field is ready. Every check searches the app's tree again, which can take seconds on a busy screen, so it
    /// checks one property (the one `typeText` checks), twice a second. When focus never shows it returns anyway: the typing that follows
    /// fails with XCUITest's own message if the field really has none.
    @MainActor
    private func focus(_ element: XCUIElement, frame: CGRect, in app: XCUIApplication, preferred: CGVector? = nil) throws {
        #if os(iOS)
        // `hasFocus` is the focus engine's (tvOS), not the keyboard's: it stays false on iOS.
        func focused() -> Bool { (element.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        // A keyboard that was not up before the tap is the field's. Looking for it searches keyboards only, so it is cheaper than `hasKeyboardFocus`.
        let keyboard = app.keyboards.firstMatch
        let keyboardWasUp = keyboard.exists
        // The keyboard may already be this field's (typing again after Send): a tap would cost seconds for nothing.
        if keyboardWasUp, focused() { return }
        let spots = [preferred, CGVector(dx: 0.5, dy: 0.5), CGVector(dx: 0.1, dy: 0.5), CGVector(dx: 0.9, dy: 0.5)].compactMap { $0 }
        for spot in spots.prefix(3) {
            touched(frame, at: spot)
            element.coordinate(withNormalizedOffset: spot).tap()
            for _ in 0..<4 {
                if (!keyboardWasUp && keyboard.exists) || focused() { return }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        #else
        touched(frame, at: preferred ?? CGVector(dx: 0.5, dy: 0.5))
        if let preferred { element.coordinate(withNormalizedOffset: preferred).click() } else { element.click() }
        #endif
    }

    /// Focuses the field and returns the keys that empty `value`, what it holds, for the caller to type with its own text. Empty when the
    /// field holds nothing, and then the field is not focused. A field with nothing in it reports its placeholder, so this may delete a
    /// key too many: harmless.
    /// iOS: tap on the text once for the caret, then press and hold at that same spot until the edit menu shows (1-2 s by hand, so hold 3 s),
    /// Select All, and one delete key replaces the selection. A press a little off the tap shows the magnifier instead of the menu.
    @MainActor
    private func clearKeys(_ element: XCUIElement, frame: CGRect, holding value: String?, in app: XCUIApplication) -> String {
        guard let old = value, !old.isEmpty else { return "" }
        #if os(iOS)
        // On the text, not the middle of the field: the caret lands where the tap is, and the field is wider than its text, so a tap in the
        // middle puts the caret at the end of the text, away from the point the hold then presses.
        // Fast tries first, each checked by reading the field back: Select All from the keyboard (the Simulator's hardware keyboard; a phone
        // without one ignores it), then a triple tap that selects the line. The menu below is the slow last resort (about 7 s).
        func emptied() -> Bool {
            let now = (element.value as? String) ?? ""
            return now.isEmpty || now == element.placeholderValue
        }
        try? focus(element, frame: frame, in: app)
        app.typeKey("a", modifierFlags: .command)
        element.typeText(XCUIKeyboardKey.delete.rawValue)
        if emptied() { return "" }
        element.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        element.typeText(XCUIKeyboardKey.delete.rawValue)
        if emptied() { return "" }
        let spot = element.coordinate(withNormalizedOffset: CGVector(dx: min(0.5, 24 / max(frame.width, 1)), dy: 0.5))
        touched(frame)
        spot.tap()
        Thread.sleep(forTimeInterval: 0.5)
        spot.press(forDuration: 3)
        let selectAll = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Select All'")).firstMatch
        if selectAll.waitForExistence(timeout: 3) { selectAll.tap() } else {
            // No menu: delete what is left of the cursor, the best that can be done.
            return String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count)
        }
        return XCUIKeyboardKey.delete.rawValue
        #else
        try? focus(element, frame: frame, in: app, preferred: CGVector(dx: 0.98, dy: 0.5))
        return String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count)
        #endif
    }

    /// The text arrives as one paste, not key by key: like a phrase the keyboard's mic hands over. `focused`: the field already has
    /// keyboard focus, so the long press alone brings up the edit menu.
    @MainActor
    private func paste(_ text: String, into element: XCUIElement, frame: CGRect, in app: XCUIApplication, focused: Bool) throws {
        #if os(iOS)
        UIPasteboard.general.string = text
        if !focused {
            touched(frame)
            element.tap()
        }
        touched(frame)
        element.press(forDuration: 1)
        let item = app.menuItems["Paste"].firstMatch
        let button = app.buttons["Paste"].firstMatch
        if item.waitForExistence(timeout: 3) { item.tap() } else if button.waitForExistence(timeout: 2) { button.tap() } else {
            throw StepFailure("no Paste in the edit menu")
        }
        // A paste from another app may ask "Allow Paste" first. Text that already arrived means it did not, so no wait for the button.
        guard (element.value as? String)?.contains(text) != true else { return }
        let allow = app.buttons["Allow Paste"].firstMatch
        if allow.waitForExistence(timeout: 2) { allow.tap() }
        #else
        throw StepFailure("paste is iOS only")
        #endif
    }

    private func flags(_ names: [String]?) -> XCUIElement.KeyModifierFlags {
        var out: XCUIElement.KeyModifierFlags = []
        for name in names ?? [] {
            switch name {
            case "command": out.insert(.command)
            case "shift": out.insert(.shift)
            case "option": out.insert(.option)
            case "control": out.insert(.control)
            default: break
            }
        }
        return out
    }

    /// The front window only: the app's own pixels, not the whole display (other apps, private content).
    @MainActor
    private func windowShot(of app: XCUIApplication) -> XCTAttachment {
        let window = app.windows.firstMatch
        #if os(macOS)
        // macOS 27.3 / Xcode 27.3: `window.screenshot()` fails the test ("Image creation failed"), so the main screen is
        // captured and cropped to the window. A window not wholly on the main screen gets the whole screen.
        // ponytail: main screen only; macOS may open the window on another display (e.g. where the pointer is), then the
        // shot is the whole main screen. Crop per display if that matters.
        let screen = XCUIScreen.main.screenshot().image
        guard window.exists, let cg = screen.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return XCTAttachment(image: screen) }
        let scale = CGFloat(cg.width) / screen.size.width
        let frame = window.frame
        let bounds = CGRect(origin: .zero, size: screen.size)
        guard bounds.contains(frame),
              let cropped = cg.cropping(to: CGRect(x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale))
        else { return XCTAttachment(image: screen) }
        return XCTAttachment(image: NSImage(cgImage: cropped, size: frame.size))
        #else
        return XCTAttachment(screenshot: window.exists ? window.screenshot() : app.screenshot())
        #endif
    }

    @MainActor
    private func union(_ rect: CGRect?, of app: XCUIApplication) -> CGRect? {
        // Only macOS crops the recording to the windows. On iOS a keyboard or system window can vanish while they are read ("No matches found
        // for Element at index 2" ended a run), and the region is the whole screen anyway.
        #if !os(macOS)
        return rect
        #else
        return app.windows.allElementsBoundByIndex.map(\.frame).filter { !$0.isEmpty }.reduce(rect) { $0?.union($1) ?? $1 }
        #endif
    }

    private func attach(_ attachment: XCTAttachment, named name: String) {
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func attach(_ text: String, named name: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
