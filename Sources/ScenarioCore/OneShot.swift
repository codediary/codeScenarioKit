import Foundation

/// A flag that exactly one caller can claim, from any thread. `ui-scenario` uses it so the first
/// SIGINT or SIGTERM starts the shutdown and a second one (the app's Stop sends both, two seconds
/// apart) does not run it again.
public final class OneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    public init() {}

    /// True for the first caller only.
    public func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }

    public var isClaimed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return claimed
    }
}
