import Foundation

/// Which step the runner is on, sent from the sandboxed UI test runner to the CLI as one loopback UDP datagram per step
/// (xcodebuild shows nothing between "Test Case started" and "passed", and the runner may not write files outside its container).
public enum StepProgress {
    public static let portKey = "SCENARIO_PROGRESS_PORT"

    /// Listens on a free loopback port; `onStep` gets each datagram's text on a background thread. Nil if no socket could be made.
    public static func listen(onStep: @escaping @Sendable (String) -> Void) -> UInt16? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        var address = loopback(port: 0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard bound == 0, named == 0 else { close(fd); return nil }
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let count = recv(fd, &buffer, buffer.count, 0)
                if count < 0 { break }
                onStep(String(decoding: buffer[..<count], as: UTF8.self))
            }
        }
        return UInt16(bigEndian: address.sin_port)
    }

    /// Sends `step` to the CLI listening on `port`. Best effort: a lost datagram only leaves the label one step behind.
    public static func send(_ step: String, port: UInt16) {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var address = loopback(port: port)
        let bytes = Array(step.utf8)
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    private static func loopback(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = port.bigEndian
        return address
    }
}
