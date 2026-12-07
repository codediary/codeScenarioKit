/// Whether a run records the screen, and whether the recording is kept (`--video`, `--video-on-fail`, `--no-video`).
public enum VideoMode: CaseIterable, Equatable, Sendable {
    /// Record and keep the video, whatever the result.
    case video
    /// Record, keep the video only when the run failed.
    case videoOnFail
    /// No recording: the report keeps its step table and screenshots.
    case noVideo

    public var records: Bool { self != .noVideo }

    /// Whether `run.mp4` is kept for a run that `passed` or not.
    public func keepsVideo(passed: Bool) -> Bool {
        switch self {
        case .video: true
        case .videoOnFail: !passed
        case .noVideo: false
        }
    }
}
