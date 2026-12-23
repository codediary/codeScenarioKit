import Foundation

/// One static page for a run: header, then a row per step with its screenshot (`shots/<n>.png`).
/// No script, no server; open it in a browser.
public func reportHTML(_ record: RunRecord, shots: Set<Int>, hasVideo: Bool = false) -> String {
    func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    let rows = record.steps.map { step in
        let shot = shots.contains(step.index) ? "<a href=\"shots/\(step.index).png\"><img src=\"shots/\(step.index).png\" width=\"260\"></a>" : ""
        return """
            <tr class="\(step.status.rawValue)"\(hasVideo ? " onclick=\"seek(\(String(format: "%.2f", record.videoTime(of: step))))\" style=\"cursor:pointer\"" : "")><td>\(step.index)</td><td>\(esc(step.action)) \(esc(step.target))</td>\
            <td>\(step.status == .passed ? "ok" : "FAIL")</td><td>\(String(format: "%.1f", step.durationSeconds))s</td>\
            <td>\(esc(step.error ?? ""))</td><td>\(shot)</td></tr>
            """
    }.joined(separator: "\n")
    return """
        <!doctype html><meta charset="utf-8"><title>\(esc(record.scenario))</title>
        <style>body{font:14px system-ui;margin:2em}td{padding:4px 10px;vertical-align:top}tr.failed{background:#fdd}\
        h1 span{color:\(record.passed ? "#2a2" : "#c22")}</style>
        <h1>\(esc(record.scenario)) <span>\(record.passed ? "PASSED" : "FAILED")</span></h1>
        <p>\(esc(([record.device, record.os].compactMap { $0 } + [String(format: "%.1f", record.durationSeconds) + "s"]).joined(separator: " · ")))</p>
        \(hasVideo ? "<video id=\"v\" src=\"run.mp4\" controls style=\"max-width:900px;max-height:560px\"></video><p>Click a step to jump to it in the video.</p><script>function seek(t){var v=document.getElementById('v');v.currentTime=t;v.play()}</script>" : "")
        <table><tr><th>#</th><th>step</th><th></th><th>time</th><th>error</th><th>screen</th></tr>
        \(rows)
        </table>
        """
}
