import Foundation

/// Where the app's windows were on the display, in points (origin top-left), and the display size in points.
/// The recording is of the whole display; this is how it gets cropped to the app.
public struct Region: Codable, Equatable, Sendable {
    public var x, y, width, height: Double
    public var screenWidth, screenHeight: Double

    public init(x: Double, y: Double, width: Double, height: Double, screenWidth: Double, screenHeight: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
        self.screenWidth = screenWidth; self.screenHeight = screenHeight
    }
}

/// One tap or click the runner made, so the video can show where it landed.
public struct Touch: Codable, Equatable, Sendable {
    /// Screen point, origin top-left: the same space as `Region`.
    public var x, y: Double
    /// Seconds since the run started, like `StepRecord.startOffset`.
    public var offset: Double

    public init(x: Double, y: Double, offset: Double) {
        self.x = x; self.y = y; self.offset = offset
    }
}

/// What the runner writes for one run, as `steps.json`. Typed text is never in it.
public struct RunRecord: Codable, Equatable, Sendable {
    public var scenario: String
    public var passed: Bool
    public var bundleID: String?
    /// Test target device, e.g. "iPhone 16 Pro" (simulator name, or the model); nil in older records.
    public var device: String?
    /// OS the test ran on, e.g. "iOS 18.2"; nil in older records.
    public var os: String?
    public var durationSeconds: Double
    public var steps: [StepRecord]
    /// Union of every app window seen during the run; nil if no window was ever found.
    /// On iOS: the whole screen, which is what the recording shows.
    public var region: Region?
    /// Seconds from the start of the test (so of the screen recording) to the first step's clock zero:
    /// the app launch. A step is at `launchSeconds + startOffset` in the video.
    public var launchSeconds: Double?
    /// Every tap or click, in order. Nil in records from before touches were kept.
    public var touches: [Touch]?

    /// Where `step` starts in the screen recording, give or take the recorder's own start-up.
    public func videoTime(of step: StepRecord) -> Double { (launchSeconds ?? 0) + step.startOffset }

    /// Where `touch` is in the screen recording, give or take the recorder's own start-up.
    public func videoTime(of touch: Touch) -> Double { (launchSeconds ?? 0) + touch.offset }

    public init(
        scenario: String, passed: Bool, bundleID: String?, durationSeconds: Double, steps: [StepRecord], region: Region? = nil,
        launchSeconds: Double? = nil, touches: [Touch]? = nil, device: String? = nil, os: String? = nil
    ) {
        self.device = device
        self.os = os
        self.region = region
        self.launchSeconds = launchSeconds
        self.touches = touches
        self.scenario = scenario
        self.passed = passed
        self.bundleID = bundleID
        self.durationSeconds = durationSeconds
        self.steps = steps
    }
}

public struct StepRecord: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case passed, failed }

    /// 1-based position in the scenario.
    public var index: Int
    public var action: String
    public var target: String
    public var status: Status
    /// Seconds since the run started, so a video can seek to the step.
    public var startOffset: Double
    public var durationSeconds: Double
    public var error: String?

    public init(
        index: Int, action: String, target: String, status: Status, startOffset: Double, durationSeconds: Double,
        error: String? = nil
    ) {
        self.index = index
        self.action = action
        self.target = target
        self.status = status
        self.startOffset = startOffset
        self.durationSeconds = durationSeconds
        self.error = error
    }
}
