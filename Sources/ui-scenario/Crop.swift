import AVFoundation
import Foundation
import QuartzCore
import ScenarioReport

/// A tap as the video shows it: seconds into the recording, and a screen point (origin top-left) in `Region`'s space.
struct VideoTouch: Equatable {
    var time: Double
    var x, y: Double
}

extension RunRecord {
    /// The run's taps placed on the recording's clock.
    var videoTouches: [VideoTouch] { (touches ?? []).map { VideoTouch(time: videoTime(of: $0), x: $0.x, y: $0.y) } }
}

/// Crops a whole-display screen recording to the app's windows, so no other app is in the video that
/// gets shared. `region` is in points; the video's pixel size gives the scale. Also halves 60 fps to 30.
/// Each of `touches` shows as a circle where it landed.
func cropVideo(_ input: URL, to output: URL, region: Region, touches: [VideoTouch] = []) async throws {
    let asset = AVURLAsset(url: input)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CropError("no video track") }
    let size = try await track.load(.naturalSize)
    let scale = size.width / region.screenWidth
    let margin = 0.0  // no margin: anything outside the window frame is another app
    // Even pixel sizes: h264 needs them.
    let x = max(0, ((region.x - margin) * scale).rounded(.down) / 2).rounded(.down) * 2
    let y = max(0, ((region.y - margin) * scale).rounded(.down) / 2).rounded(.down) * 2
    let width = min(size.width - x, ((region.width + 2 * margin) * scale / 2).rounded(.up) * 2)
    let height = min(size.height - y, ((region.height + 2 * margin) * scale / 2).rounded(.up) * 2)

    let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
    layer.setTransform(CGAffineTransform(translationX: -x, y: -y), at: .zero)
    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
    instruction.layerInstructions = [layer]
    let composition = AVMutableVideoComposition()
    composition.renderSize = CGSize(width: width, height: height)
    composition.frameDuration = CMTime(value: 1, timescale: 30)
    composition.instructions = [instruction]
    if !touches.isEmpty {
        let points = touches.map { VideoTouch(time: $0.time, x: $0.x * scale - x, y: $0.y * scale - y) }
        composition.animationTool = tapCircles(points, size: composition.renderSize, radius: 22 * scale)
    }

    guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else { throw CropError("no exporter") }
    export.videoComposition = composition
    try? FileManager.default.removeItem(at: output)
    try await export.export(to: output, as: .mp4)
}

/// An iPhone recording is already just the app; this only makes the file small (the long side becomes 640, about what the report shows).
/// With `touches` and the `screen` they are in (points), each shows as a circle where it landed.
func shrinkVideo(_ input: URL, to output: URL, touches: [VideoTouch] = [], screen: Region? = nil) async throws {
    let asset = AVURLAsset(url: input)
    guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset640x480) else { throw CropError("no exporter") }
    if !touches.isEmpty, let screen, screen.screenWidth > 0 {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CropError("no video track") }
        let (natural, turn) = try await track.load(.naturalSize, .preferredTransform)
        let shown = CGRect(origin: .zero, size: natural).applying(turn).size
        let shrink = min(1, 640 / max(shown.width, shown.height))
        // Even pixel sizes: h264 needs them.
        let size = CGSize(width: (shown.width * shrink / 2).rounded() * 2, height: (shown.height * shrink / 2).rounded() * 2)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(turn.concatenating(CGAffineTransform(scaleX: shrink, y: shrink)), at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
        instruction.layerInstructions = [layer]
        let composition = AVMutableVideoComposition()
        composition.renderSize = size
        composition.frameDuration = CMTime(value: 1, timescale: 30)
        composition.instructions = [instruction]
        let scale = size.width / screen.screenWidth
        let points = touches.map { VideoTouch(time: $0.time, x: $0.x * scale, y: $0.y * scale) }
        composition.animationTool = tapCircles(points, size: size, radius: 22 * scale)
        export.videoComposition = composition
    }
    try? FileManager.default.removeItem(at: output)
    try await export.export(to: output, as: .mp4)
}

/// Draws a circle that pops in and fades out at each touch. `touches` are in the rendered video's pixels, origin top-left.
func tapCircles(_ touches: [VideoTouch], size: CGSize, radius: CGFloat) -> AVVideoCompositionCoreAnimationTool {
    let frame = CGRect(origin: .zero, size: size)
    let parent = CALayer()
    parent.frame = frame
    let video = CALayer()
    video.frame = frame
    parent.addSublayer(video)
    for touch in touches {
        let circle = CAShapeLayer()
        circle.bounds = CGRect(x: 0, y: 0, width: 2 * radius, height: 2 * radius)
        // Core Animation's origin is bottom-left here; the touch is from the top.
        circle.position = CGPoint(x: touch.x, y: size.height - touch.y)
        circle.path = CGPath(ellipseIn: circle.bounds.insetBy(dx: radius * 0.1, dy: radius * 0.1), transform: nil)
        circle.fillColor = CGColor(red: 1, green: 1, blue: 1, alpha: 0.45)
        circle.strokeColor = CGColor(red: 0, green: 0, blue: 0, alpha: 0.55)
        circle.lineWidth = max(1.5, radius * 0.08)
        circle.opacity = 0

        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.1, 0.6, 1]
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.6
        grow.toValue = 1.2
        let group = CAAnimationGroup()
        group.animations = [fade, grow]
        group.duration = 0.6
        // Zero means "now" to Core Animation, so the video's start has its own constant.
        group.beginTime = AVCoreAnimationBeginTimeAtZero + max(0, touch.time)
        group.fillMode = .both
        group.isRemovedOnCompletion = false
        circle.add(group, forKey: "tap")
        parent.addSublayer(circle)
    }
    return AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: video, in: parent)
}

struct CropError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Runs async work to completion from synchronous code.
func blocking(_ work: @escaping @Sendable () async throws -> Void) throws {
    let box = ResultBox()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do { try await work() } catch { box.error = error }
        done.signal()
    }
    done.wait()
    if let error = box.error { throw error }
}

final class ResultBox: @unchecked Sendable { var error: Error? }
