import Testing
@testable import ScenarioCore

@Suite struct VideoModeTests {
    @Test func keepsVideoByResult() {
        #expect(VideoMode.video.keepsVideo(passed: true))
        #expect(VideoMode.video.keepsVideo(passed: false))
        #expect(!VideoMode.videoOnFail.keepsVideo(passed: true))
        #expect(VideoMode.videoOnFail.keepsVideo(passed: false))
        #expect(!VideoMode.noVideo.keepsVideo(passed: false))
    }

    @Test func onlyNoVideoSkipsRecording() {
        #expect(VideoMode.video.records && VideoMode.videoOnFail.records && !VideoMode.noVideo.records)
    }
}
