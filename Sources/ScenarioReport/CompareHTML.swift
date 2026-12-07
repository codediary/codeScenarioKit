import Foundation

/// One run of a scenario in a comparison: its record, a label for the header, the step screenshots
/// it has (`<folder>/shots/<n>.png`), and whether it has a video (`<folder>/run.mp4`).
public struct CompareSide: Sendable {
    public var folder: String
    public var label: String
    public var record: RunRecord
    public var shots: Set<Int>
    public var hasVideo: Bool

    public init(folder: String, label: String, record: RunRecord, shots: Set<Int>, hasVideo: Bool) {
        self.folder = folder; self.label = label; self.record = record; self.shots = shots; self.hasVideo = hasVideo
    }
}

/// One static page that puts the same scenario run on two versions side by side: both videos
/// (play, pause and seek follow the left one; clicking a step jumps both to it) and a row per step with
/// both results, both durations and both screenshots. A row where the results differ is marked.
public func compareHTML(before: CompareSide, after: CompareSide) -> String {
    func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    func cell(_ side: CompareSide, _ step: StepRecord?) -> String {
        guard let step else { return "<td>-</td><td></td>" }
        let shot = side.shots.contains(step.index)
            ? "<a href=\"\(side.folder)/shots/\(step.index).png\"><img src=\"\(side.folder)/shots/\(step.index).png\" width=\"220\"></a>" : ""
        let error = step.error.map { "<br><small>\(esc($0))</small>" } ?? ""
        return "<td class=\"\(step.status.rawValue)\">\(step.status == .passed ? "ok" : "FAIL") \(String(format: "%.1f", step.durationSeconds))s\(error)</td><td>\(shot)</td>"
    }
    let videos = before.hasVideo && after.hasVideo
    let count = max(before.record.steps.count, after.record.steps.count)
    let rows = (0..<count).map { i -> String in
        let b = i < before.record.steps.count ? before.record.steps[i] : nil
        let a = i < after.record.steps.count ? after.record.steps[i] : nil
        let differs = b?.status != a?.status
        let seek = videos && b != nil && a != nil
            ? " onclick=\"seek(\(String(format: "%.2f", before.record.videoTime(of: b!))),\(String(format: "%.2f", after.record.videoTime(of: a!))))\" style=\"cursor:pointer\"" : ""
        let name = esc([b, a].compactMap { $0 }.first.map { "\($0.action) \($0.target)" } ?? "")
        return "<tr class=\"\(differs ? "diff" : "")\"\(seek)><td>\(i + 1)</td><td>\(name)\(differs ? " <b>differs</b>" : "")</td>\(cell(before, b))\(cell(after, a))</tr>"
    }.joined(separator: "\n")
    func head(_ side: CompareSide, _ title: String) -> String {
        "<th colspan=\"2\">\(title): \(esc(side.label)) <span class=\"\(side.record.passed ? "passed" : "failed")\">\(side.record.passed ? "PASSED" : "FAILED")</span> \(String(format: "%.1f", side.record.durationSeconds))s</th>"
    }
    let offset = (after.record.launchSeconds ?? 0) - (before.record.launchSeconds ?? 0)
    let player = videos ? """
        <div style="display:flex;gap:12px"><video id="a" src="\(before.folder)/run.mp4" controls style="max-width:600px;max-height:480px"></video>\
        <video id="b" src="\(after.folder)/run.mp4" muted style="max-width:600px;max-height:480px"></video></div>
        <p>Play, pause and seek the left video; the right one follows. Click a step to jump both to it.</p>
        <script>var a=document.getElementById('a'),b=document.getElementById('b'),off=\(String(format: "%.2f", offset));\
        function sync(){b.currentTime=Math.max(0,a.currentTime+off)}\
        a.onplay=function(){sync();b.play()};a.onpause=function(){b.pause()};a.onseeked=sync;\
        function seek(x,y){a.currentTime=x;b.currentTime=y;a.play();b.play()}</script>
        """ : ""
    return """
        <!doctype html><meta charset="utf-8"><title>\(esc(before.record.scenario)) - before and after</title>
        <style>body{font:14px system-ui;margin:2em}td,th{padding:4px 10px;vertical-align:top;text-align:left}\
        tr.diff{background:#ffe9b3}td.failed{background:#fdd}.passed{color:#2a2}.failed{color:#c22}</style>
        <h1>\(esc(before.record.scenario))</h1>
        \(player)
        <table><tr><th></th><th></th>\(head(before, "before"))\(head(after, "after"))</tr>
        \(rows)
        </table>
        """
}
