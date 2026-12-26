import Foundation

/// Low-passed audio at a control rate the haptic service can keep up with.
struct AudioSignal: Sendable {
    static let rate = 500
    static let cutoff = 160.0
    var frames: [Float]
    var duration: Double

    static func motorValue(_ value: Float, _ strength: Int) -> Int { Int(max(0, min(1, value)) * Float(strength)) }
}

/// Two cascaded one-pole filters suppress high frequencies before control-rate sampling.
struct AudioReducer {
    private let sampleRate: Double, alpha: Double
    private var s1 = 0.0, s2 = 0.0, sum = 0.0, samples = 0, count = 0
    private var frames: [Float] = []

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        alpha = 1 - exp(-2 * Double.pi * AudioSignal.cutoff / sampleRate)
    }

    mutating func add(_ mono: Double) {
        let x = mono.isFinite ? max(-1, min(1, mono)) : 0
        s1 += alpha * (x - s1); s2 += alpha * (s1 - s2)
        sum += s2; samples += 1; count += 1
        if Int(Double(count) * Double(AudioSignal.rate) / sampleRate) > frames.count { flush() }
    }

    private mutating func flush() { frames.append(Float(sum / Double(samples))); sum = 0; samples = 0 }

    mutating func finish() -> AudioSignal {
        if samples > 0 { flush() }
        let peak = frames.reduce(Float(0)) { max($0, abs($1)) }
        if peak > 0.01 { frames = frames.map { $0 * 0.95 / peak } }
        return AudioSignal(frames: frames, duration: Double(count) / sampleRate)
    }
}

/// Worker thread that gates a constant pulse, or plays an audio waveform, on the motors.
final class PulseDriver: @unchecked Sendable {
    private enum Job {
        case idle
        case pulse(levels: Levels, hz: Double, duty: Double, end: Double)
        case audio(signal: AudioSignal, mode: Int, strength: Int)
    }
    private let output: MotorOutput
    private let lock = NSLock(), wake = WakeEvent()
    private var job = Job.idle, epoch = 0.0, edge = 0, lastOn = false, audioFrame = -1
    private var sent = 0, missed = 0, pulseSession = false, running = false, _error = ""

    init(output: MotorOutput) { self.output = output }
    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    private func ensureWorker() {
        if running { return }
        running = true
        let thread = Thread { [self] in loop() }
        thread.name = "Rumble signal"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Returns the last failure once, then clears it.
    func takeError() -> String { locked { defer { _error = "" }; return _error } }
    var diagnostics: String {
        locked { pulseSession ? "Mac側の指令 \(sent)回 / 切替の取りこぼし \(missed)回（実機の受信は未測定）" : "" }
    }
    /// nil when no waveform is playing.
    var audioPosition: Double? { locked { if case .audio = job { return monotonicNow() - epoch }; return nil } }

    func start(_ levels: Levels, hz: Double, duty: Double, seconds: Double) -> Bool {
        guard hz > 0, hz <= 20000, duty > 0, duty < 1, seconds > 0, seconds <= 7200 else { return false }
        return locked {
            job = .idle; _error = ""
            sent = 0; missed = 0; edge = 0; pulseSession = true
            epoch = monotonicNow()
            guard output.send(levels) else { output.silence(); return false }
            sent = 1; lastOn = true
            job = .pulse(levels: levels, hz: hz, duty: duty, end: epoch + seconds)
            ensureWorker(); wake.set()
            return true
        }
    }

    func startAudio(_ signal: AudioSignal, mode: Int, strength: Int) -> Bool {
        locked {
            job = .idle; _error = ""; pulseSession = false; audioFrame = -1
            guard output.send(silentLevels) else { return false }
            epoch = monotonicNow()
            job = .audio(signal: signal, mode: mode, strength: strength)
            ensureWorker(); wake.set()
            return true
        }
    }

    func stop() { locked { job = .idle; output.silence() }; wake.set() }

    private func fail(_ message: String) { _error = message; job = .idle; output.silence() }

    private func loop() {
        while true {
            let target: Double? = locked {
                let now = monotonicNow()
                switch job {
                case .idle: return nil
                case let .audio(signal, mode, strength):
                    let frame = Int((now - epoch) * Double(AudioSignal.rate))
                    if frame >= signal.frames.count { job = .idle; output.silence(); return nil }
                    if frame != audioFrame {
                        let v = AudioSignal.motorValue(signal.frames[frame], strength)
                        guard output.send(MotorLevels.route(mode, v, v, v, v)) else { fail("波形の送信に失敗しました"); return nil }
                        audioFrame = frame
                    }
                    return epoch + Double(frame + 1) / Double(AudioSignal.rate)
                case let .pulse(levels, hz, duty, end):
                    if now >= end { job = .idle; output.silence(); return nil }
                    let current = PulseTiming.edge(now - epoch, hz, duty), on = current & 1 == 0
                    // Skip expired edges rather than sending a burst of stale commands.
                    if current > edge {
                        missed += max(0, current - edge - 1)
                        if on != lastOn {
                            guard output.send(on ? levels : silentLevels) else { fail("振動の送信に失敗しました"); return nil }
                            sent += 1; lastOn = on
                        } else { missed += 1 }
                        edge = current
                    }
                    return min(end, epoch + PulseTiming.nextSeconds(current, hz, duty))
                }
            }
            PulseTiming.wait(until: target, wake)
        }
    }
}
