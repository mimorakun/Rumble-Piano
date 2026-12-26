import Foundation

/// Absolute deadlines avoid accumulating API and sleep duration into each period.
enum PulseTiming {
    /// Even edges are ON, odd edges are OFF.
    static func edge(_ seconds: Double, _ hz: Double, _ duty: Double) -> Int {
        let cycles = seconds * hz, whole = cycles.rounded(.down)
        return Int(whole) * 2 + (cycles - whole >= duty ? 1 : 0)
    }

    static func nextSeconds(_ edge: Int, _ hz: Double, _ duty: Double) -> Double {
        (Double(edge / 2) + (edge & 1 == 0 ? duty : 1)) / hz
    }

    static func gate(_ seconds: Double, _ hz: Double, _ duty: Double) -> Bool {
        (seconds * hz).truncatingRemainder(dividingBy: 1) < duty
    }

    /// Sleeps for the coarse part and polls only the short final interval.
    /// `target` is on the monotonicNow() clock; nil means idle.
    static func wait(until target: Double?, _ wake: WakeEvent) {
        guard let target = target else { _ = wake.wait(seconds: 0.05); return }
        while true {
            let left = target - monotonicNow()
            if left <= 0 || wake.wait(seconds: 0) { return }
            if left >= 0.0015 {
                if wake.wait(seconds: left - 0.0005) { return }
            }
        }
    }
}
