import Foundation

struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func need(_ condition: Bool, _ message: String) throws {
    if !condition { throw AppError(message) }
}

/// Monotonic time in seconds.
func monotonicNow() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

/// Auto-reset event: any number of set() calls releases exactly one wait.
final class WakeEvent: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var signaled = false

    func set() {
        lock.lock(); defer { lock.unlock() }
        if !signaled { signaled = true; semaphore.signal() }
    }

    func wait(seconds: Double) -> Bool {
        let nanos = UInt64(max(0, seconds) * 1e9)
        let limit = DispatchTime(uptimeNanoseconds: DispatchTime.now().uptimeNanoseconds + nanos)
        guard semaphore.wait(timeout: limit) == .success else { return false }
        lock.lock(); signaled = false; lock.unlock()
        return true
    }
}

/// Four motor levels, 0...65535: left, right, left trigger, right trigger.
typealias Levels = [Int]
let silentLevels: Levels = [0, 0, 0, 0]

protocol MotorOutput: AnyObject {
    /// Returns false if the controller could not be driven.
    func send(_ levels: Levels) -> Bool
    func silence()
}

enum MotorLevels {
    static let modeNames = ["左右のモーター", "左のみ（低域）", "右のみ（高域）", "左右トリガーのみ",
                            "左トリガーのみ", "右トリガーのみ", "全4モーター"]
    static func usesTriggers(_ mode: Int) -> Bool { mode >= 3 }
    static func route(_ mode: Int, _ l: Int, _ r: Int, _ lt: Int, _ rt: Int) -> Levels {
        [[0, 1, 6].contains(mode) ? l : 0,
         [0, 2, 6].contains(mode) ? r : 0,
         [3, 4, 6].contains(mode) ? lt : 0,
         [3, 5, 6].contains(mode) ? rt : 0]
    }
}
