import Foundation

/// How fast a rumble motor spins at each level. Its spin rate is the pitch it hums at.
struct MotorTuning: Codable, Equatable {
    struct Point: Codable, Equatable {
        var percent: Int
        var hz: Double
        /// 0...1 relative to the motor's loudest point, which is where the pad's body resonates.
        var loudness: Double
    }
    /// Ascending in both percent and hz.
    var points: [Point]

    var minHz: Double { points.first?.hz ?? 0 }
    var maxHz: Double { points.last?.hz ?? 0 }
    var loudest: Point? { points.max { $0.loudness < $1.loudness } }

    private func interpolate(_ hz: Double, _ value: (Point) -> Double) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if hz <= first.hz { return value(first) }
        if hz >= last.hz { return value(last) }
        let i = points.firstIndex { $0.hz >= hz }!
        let a = points[i - 1], b = points[i]
        return value(a) + (value(b) - value(a)) * (hz - a.hz) / max(1e-9, b.hz - a.hz)
    }
    func percent(for hz: Double) -> Double { interpolate(hz) { Double($0.percent) } }
    func loudness(at hz: Double) -> Double { interpolate(hz) { $0.loudness } }
    /// A quarter tone of tolerance at both ends.
    func reaches(_ hz: Double) -> Bool { hz >= minHz / 1.03 && hz <= maxHz * 1.03 }

    /// Motor level (0...65535) for a pitch. Pitches out of range move by octaves, then to the nearest end.
    func level(for hz: Double) -> Int {
        var f = hz
        while f > maxHz * 1.03 && f / 2 >= minHz / 1.03 { f /= 2 }
        while f < minHz / 1.03 && f * 2 <= maxHz * 1.03 { f *= 2 }
        return MotorTuning.level(percent: percent(for: f))
    }
    /// Rounded up so that a pad with 100 steps gets exactly the measured step.
    static func level(percent: Double) -> Int { min(65535, Int((percent.rounded() * 65535 / 100).rounded(.up))) }
}

/// Tuned motors together with the transposition that suits a piece of music.
struct TunedVoice {
    static let kick = 0.035, releaseGap = 0.06
    /// Keyed by motor: 2 left trigger, 3 right trigger.
    var motors: [Int: MotorTuning]
    /// Semitones added to every note.
    private(set) var shift = 0
    /// Share of the playing time that is reachable without changing octave.
    private(set) var coverage = 1.0

    init(motors: [Int: MotorTuning], notes: [(pitch: Int, seconds: Double)]) {
        self.motors = motors
        let total = notes.reduce(0) { $0 + $1.seconds }
        guard total > 0, !motors.isEmpty else { return }
        var weights = [Double](repeating: 0, count: 128)
        for n in notes { weights[n.pitch] += n.seconds / total }
        var best = -1.0
        for s in -96...96 {
            var reach = 0.0, loud = 0.0
            for (pitch, w) in weights.enumerated() where w > 0 {
                let hz = MidiSong.frequency(pitch + s, 1)
                for m in motors.values where m.reaches(hz) {
                    reach += w / Double(motors.count)
                    loud += w * m.loudness(at: hz) / Double(motors.count)
                }
            }
            // Reaching every note matters most, then resonance, then keeping the written key.
            let score = reach + loud * 0.15 + (s % 12 == 0 ? 0.03 : 0) - Double(abs(s)) * 1e-5
            if score > best { best = score; shift = s; coverage = reach }
        }
    }

    func level(motor: Int, pitch: Int) -> Int? { motors[motor]?.level(for: MidiSong.frequency(pitch + shift, 1)) }
}

/// Finds the hum of a motor in microphone recordings.
enum HumAnalyzer {
    static let lowest = 30, highest = 420, harmonics = 6
    private static let top = highest * harmonics + 60

    struct Spectrum { var bins: [Double]; var power: Double }

    /// Magnitudes at 1 Hz steps.
    static func spectrum(_ samples: [Float], sampleRate: Double) -> Spectrum {
        // Averaging blocks of samples lowers the rate; only the range below `top` is used.
        let k = max(1, Int(sampleRate / 8000)), n = samples.count / k, rate = sampleRate / Double(k)
        guard n > 64 else { return Spectrum(bins: [Double](repeating: 0, count: top + 1), power: 0) }
        var x = [Double](repeating: 0, count: n)
        for i in 0..<n { var s = 0.0; for j in 0..<k { s += Double(samples[i * k + j]) }; x[i] = s / Double(k) }
        let mean = x.reduce(0, +) / Double(n)
        for i in 0..<n { x[i] = (x[i] - mean) * (0.5 - 0.5 * cos(2 * .pi * Double(i) / Double(n - 1))) }
        var bins = [Double](repeating: 0, count: top + 1), power = 0.0
        for f in 20...min(top, Int(rate / 2) - 1) {
            let c = 2 * cos(2 * .pi * Double(f) / rate)
            var a = 0.0, b = 0.0
            for v in x { let t = v + c * a - b; b = a; a = t }
            let p = max(0, a * a + b * b - c * a * b)
            bins[f] = p.squareRoot() / Double(n)
            power += p
        }
        return Spectrum(bins: bins, power: power.squareRoot() / Double(n))
    }

    /// Peaks above both the room noise and their neighborhood, on a log scale.
    private static func peaks(_ s: Spectrum, noise: Spectrum) -> [Double] {
        var result = [Double](repeating: 0, count: top + 1)
        for f in 25...(top - 30) {
            let around = s.bins[max(20, f - 25)...min(top, f + 25)].sorted()
            let room = noise.bins[max(20, f - 3)...min(top, f + 3)].max()!
            let floor = max(around[around.count / 2], room, 1e-12)
            result[f] = min(4, max(0, log(s.bins[f] / floor)))
        }
        return result
    }

    private static func scores(_ peaks: [Double]) -> [Double] {
        (lowest...highest).map { f in
            var sum = 0.0, weight = 1.0
            for h in 1...harmonics {
                sum += weight * peaks[max(peaks[h * f - 1] > peaks[h * f] ? h * f - 1 : h * f, 0)]
                // Energy halfway between harmonics means the real hum is lower.
                sum -= 0.6 * weight * peaks[h * f - f / 2]
                weight *= 0.8
            }
            return sum
        }
    }

    struct Fit { var points: [MotorTuning.Point]; var confidence: [Double] }

    /// `takes` must be ordered from the highest level down: a motor only slows down as its level falls,
    /// so the pitches are found together as one falling line instead of one by one.
    static func fit(_ takes: [(percent: Int, spectrum: Spectrum)], noise: Spectrum) -> Fit {
        guard !takes.isEmpty else { return Fit(points: [], confidence: []) }
        let table = takes.map { scores(peaks($0.spectrum, noise: noise)) }
        let states = highest - lowest + 1
        var best = table[0], back: [[Int]] = []
        for row in table.dropFirst() {
            var next = [Double](repeating: -.infinity, count: states), from = [Int](repeating: 0, count: states)
            for j in 0..<states {
                // Previous (higher) level: same pitch, or up to a third faster.
                let f = Double(j + lowest)
                let hi = min(states - 1, Int(f * 1.33) - lowest)
                for i in max(0, j - 2)...max(j, hi) where best[i] > next[j] { next[j] = best[i]; from[j] = i }
                next[j] += row[j]
            }
            best = next; back.append(from)
        }
        var state = best.indices.max { best[$0] < best[$1] }!
        var path = [state]
        for from in back.reversed() { state = from[state]; path.append(state) }
        path.reverse()
        let loudest = max(1e-12, takes.map { $0.spectrum.power }.max()!)
        var points: [MotorTuning.Point] = [], confidence: [Double] = []
        for (i, take) in takes.enumerated() {
            points.append(MotorTuning.Point(percent: take.percent, hz: Double(path[i] + lowest), loudness: take.spectrum.power / loudest))
            confidence.append(table[i][path[i]])
        }
        return Fit(points: points, confidence: confidence)
    }

    /// Keeps the clearly heard points; nil when they are too few to play a tune.
    static func tuning(_ fit: Fit) -> MotorTuning? {
        var kept: [MotorTuning.Point] = []
        for (p, c) in zip(fit.points, fit.confidence).reversed() where c >= 1.5 {
            if let last = kept.last, p.hz <= last.hz { continue }
            kept.append(p)
        }
        guard kept.count >= 4, kept.last!.hz >= kept.first!.hz * 1.15 else { return nil }
        return MotorTuning(points: kept)
    }
}
