import Foundation

/// Port of the Windows version's tests. Uses fake sound and motor outputs only.
enum SelfTests {
    private final class FakeMotors: MotorOutput, @unchecked Sendable {
        private let lock = NSLock()
        private var _last: Levels?, _sends = 0, _fail = false
        var last: Levels? { get { lock.lock(); defer { lock.unlock() }; return _last } set { lock.lock(); _last = newValue; lock.unlock() } }
        var sends: Int { lock.lock(); defer { lock.unlock() }; return _sends }
        var fail: Bool { get { lock.lock(); defer { lock.unlock() }; return _fail } set { lock.lock(); _fail = newValue; lock.unlock() } }
        func send(_ l: Levels) -> Bool { lock.lock(); defer { lock.unlock() }; if _fail { return false }; _last = l; _sends += 1; return true }
        func silence() { last = silentLevels }
    }
    private final class FakeSound: MidiOutput {
        var sent: [MidiMessage] = [], resets = 0, fail = false, closed = false
        func send(_ m: MidiMessage) throws { if fail { throw AppError("injected MIDI failure") }; sent.append(m) }
        func reset() { resets += 1 }
        func close() { closed = true }
    }
    private static func until(_ condition: () -> Bool) -> Bool {
        let end = monotonicNow() + 2
        while monotonicNow() < end { if condition() { return true }; usleep(500) }
        return condition()
    }
    private static func rejects(_ body: () throws -> Void) -> Bool { do { try body(); return false } catch { return true } }
    private static func file(_ format: UInt8, _ tracks: [UInt8]...) -> [UInt8] {
        var b: [UInt8] = [77, 84, 104, 100, 0, 0, 0, 6, 0, format, 0, UInt8(tracks.count), 1, 224]
        for t in tracks { b += [77, 84, 114, 107, 0, 0, UInt8(t.count >> 8), UInt8(t.count & 255)] + t }
        return b
    }

    static let all: [(String, () throws -> Void)] = [
        ("テキスト楽譜・調整値", score), ("モーター振り分け", routing), ("パルス境界", pulse), ("MIDI解析", midi),
        ("音声とMIDI振動の同期", sync), ("4モーター同時割り当て", mixer), ("1パート振動", single),
        ("再生スレッド", playback), ("パルス送信スレッド", driver), ("低音波形", audio), ("USBパッドの通信", gip), ("トリガーの調律", tuning),
    ]

    static func run() -> Bool {
        var ok = true
        for (name, test) in all {
            do { try test(); print("PASS  \(name)") }
            catch { ok = false; print("FAIL  \(name): \(error.localizedDescription)") }
        }
        return ok
    }

    static func score() throws {
        try need(Score.parse("C4:2 R:0.5\r\nド↑").count == 3, "parse")
        for (_, text) in Score.presets { _ = try Score.parse(text) }
        for s in ["", "X4", "C4:0", "C4:NaN", "C4:Infinity", "C4:1:2", "C4:"] {
            try need(rejects { _ = try Score.parse(s) }, "accepted \(s)")
        }
        try need(abs(Score.frequency(7, 4) / Score.frequency(0, 4) - 2) < 1e-6 && abs(Score.frequency(0, 4) - 65.4064) < 0.001, "frequency")
        var c = Calibration(); c.rows[3][2] = 123
        try need(Calibration(text: c.text) == c, "calibration round trip")
        let old = Calibration(text: [String](repeating: "1,2", count: 8).joined(separator: "\r\n"))
        try need(old?.rows[0] == [1, 2, 8000, 8000], "two-motor calibration file")
        try need(Calibration(text: "1,2\n") == nil && Calibration(text: [String](repeating: "1,70000", count: 8).joined(separator: "\n")) == nil, "bad calibration")
    }

    static func routing() throws {
        let expected = [[11, 22, 0, 0], [11, 0, 0, 0], [0, 22, 0, 0], [0, 0, 33, 44], [0, 0, 33, 0], [0, 0, 0, 44], [11, 22, 33, 44]]
        for m in 0..<7 { try need(MotorLevels.route(m, 11, 22, 33, 44) == expected[m], "mode \(m)") }
    }

    static func pulse() throws {
        for hz in [5.0, 16.3516, 65.4064, 130.8128, 523.251, 2000] {
            for duty in [0.1, 0.5, 0.9] {
                for edge in 0..<20000 {
                    let next = PulseTiming.nextSeconds(edge, hz, duty), e = 1e-7 / hz
                    try need(PulseTiming.edge(next - e, hz, duty) == edge, "state before boundary")
                    try need(PulseTiming.edge(next + e, hz, duty) == edge + 1, "state after boundary")
                    try need(PulseTiming.nextSeconds(edge + 1, hz, duty) > next, "monotonic deadlines")
                }
            }
        }
        try need(PulseTiming.edge(0.101, 5, 0.5) == 1 && PulseTiming.edge(0.201, 5, 0.5) == 2, "5Hz diagnostic")
        try need(PulseTiming.edge(0.046, 100, 0.1) == 9, "late wake skips obsolete edges")
        let wake = WakeEvent(), start = monotonicNow()
        wake.set(); wake.set()
        PulseTiming.wait(until: start + 60, wake)
        try need(monotonicNow() - start < 2, "interruptible deadline")
        try need(!wake.wait(seconds: 0), "auto reset")
        let target = monotonicNow() + 0.02
        PulseTiming.wait(until: target, wake)
        try need(monotonicNow() >= target, "waits for the deadline")
    }

    static func midi() throws {
        // 480 ticks = quarter note. Tempo changes from 120 to 60 BPM at tick 480.
        let tempo: [UInt8] = [0, 255, 81, 3, 7, 161, 32, 131, 96, 255, 81, 3, 15, 66, 64, 131, 96, 255, 47, 0]
        let notes: [UInt8] = [0, 144, 60, 100, 129, 112, 64, 80, 129, 112, 60, 0, 131, 96, 64, 0, 0, 255, 47, 0]
        let song = try MidiSong.parse(file(1, tempo, notes))
        try need(song.tones.count == 2 && abs(song.duration - 1.5) < 1e-8, "format 1, running status, tempo map")
        let s = song.build(song.parts[0])
        try need(s.map { $0.pitch } == [60, 64, 64], "highest-note selection")
        try need(abs(s[0].end - 0.25) < 1e-8 && abs(s[2].end - 1.5) < 1e-8, "timing across tempo change")
        try need(MidiSong.noteName(61) == "C#4" && abs(MidiSong.frequency(69, 1) - 440) < 1e-8, "chromatic notes")
        let one = try MidiSong.parse(file(0, [0, 153, 36, 100, 0, 144, 61, 100, 131, 96, 128, 61, 0, 0, 137, 36, 0, 0, 255, 47, 0]))
        try need(one.parts.count == 3 && one.build(one.parts[0])[0].pitch == 61 && abs(one.duration - 0.5) < 1e-8, "channels and drum exclusion")
        try need(MidiSong.parse(file(0, [0, 240, 2, 1, 247, 0, 144, 60, 100, 131, 96, 128, 60, 0, 0, 255, 47, 0])).tones.count == 1, "sysex skip")
        let hanging = try MidiSong.parse(file(0, [0, 192, 40, 0, 153, 36, 100, 131, 96, 255, 47, 0]))
        try need(hanging.tones[0].channel == 9 && hanging.tones[0].pitch == 36 && abs(hanging.tones[0].end - 0.5) < 1e-8, "unterminated note")
        let overlap = MidiSong(tones: [MidiTone(start: 0.5, end: 2, pitch: 60, velocity: 100), MidiTone(start: 1, end: 1.5, pitch: 72, velocity: 100)])
        try need(overlap.build(MidiPart(track: -1)).map { $0.pitch } == [-1, 60, 72, 60], "rest and lower-note resume")
        var smpte = file(0, notes); smpte[12] = 255
        for b in [[], file(2, notes), smpte, Array(file(0, notes).dropLast()), file(0, [0, 60, 100, 0, 255, 47, 0]),
                  file(0, [0, 255, 81, 3, 0, 0, 0, 0, 255, 47, 0])] {
            try need(rejects { _ = try MidiSong.parse(b) }, "invalid input accepted")
        }
        // Corrupt input must be rejected or parsed, never crash.
        let good = file(1, tempo, notes)
        for i in good.indices { for v in [0, 127, 128, 255] as [UInt8] { var b = good; b[i] = v; _ = try? MidiSong.parse(b) } }
        for n in good.indices { _ = try? MidiSong.parse(Array(good[..<n])) }
    }

    static func sync() throws {
        let track: [UInt8] = [0, 192, 40, 0, 176, 64, 127, 0, 224, 1, 65, 0, 144, 60, 90, 0, 144, 64, 70, 131, 96, 255, 81, 3, 15, 66, 64,
                              131, 96, 128, 60, 0, 0, 128, 64, 0, 0, 176, 64, 0, 0, 255, 47, 0]
        let song = try MidiSong.parse(file(0, track))
        try need(song.messages.count == 8 && abs(song.duration - 1.5) < 1e-8, "channel events and tempo map")
        try need(song.initialProgram(song.parts[1]) == 40, "initial program")
        for speed in [0.5, 1, 2] {
            for offset in [-0.2, 0, 0.2] {
                let sound = FakeSound(), motors = FakeMotors()
                let vib = SinglePartVibration(slices: song.build(song.parts[0]), mode: 0, strength: 12700, pulse: PulseSettings(),
                                              speed: speed, output: motors, driver: PulseDriver(output: motors))
                let c = MidiSyncCursor(song: song, output: sound, vibration: vib, speed: speed, offset: offset)
                let base = max(0, -offset) + max(0, offset)
                try c.step(0)
                if offset < 0 { try need(sound.sent.isEmpty && c.pitch == 64, "vibration ahead of audio") }
                if offset > 0 { try need(sound.sent.count == 5 && c.pitch == -1, "vibration delayed") }
                try c.step(base + 0.1)
                try need(sound.sent.count == 5 && c.pitch == 64 && motors.last == [7000, 7000, 0, 0], "polyphony, highest note vibrates")
                try c.silence()
                try need(sound.resets == 1 && motors.last == silentLevels, "pause silences both")
                let before = sound.sent.count
                try c.restore()
                try need(sound.sent.count - before == 5, "resume state and held notes")
                try c.step(base + 0.11)
                try need(motors.last == [7000, 7000, 0, 0], "resume vibration")
                try c.step(base + 1.5 / speed + 0.01)
                try need(c.complete && motors.last == silentLevels, "completion waits for delayed vibration")
                try need(sound.sent.last?.status == 176 && sound.sent.last?.data2 == 0, "sustain release preserved")
            }
        }
    }

    private static func fourParts() -> (MidiSong, [MotorAssignment]) {
        var song = MidiSong(); song.duration = 2
        song.tones = [MidiTone(track: 0, channel: 0, start: 0, end: 0.5, pitch: 60, velocity: 100),
                      MidiTone(track: 1, channel: 1, start: 0.1, end: 1, pitch: 67, velocity: 80),
                      MidiTone(track: 2, channel: 9, start: 0.2, end: 0.3, pitch: 36, velocity: 127),
                      MidiTone(track: 3, channel: 3, start: 0.15, end: 0.8, pitch: 72, velocity: 60)]
        return (song, (0..<4).map { MotorAssignment(part: MidiPart(track: $0, channel: $0 == 2 ? 9 : $0), motor: $0) })
    }

    static func mixer() throws {
        var (song, routes) = fourParts()
        let motors = FakeMotors()
        func make(_ pulse: Bool = false, _ speed: Double = 1) -> MotorMixer {
            MotorMixer(song: song, assignments: routes, strength: 12700, pulse: PulseSettings(enabled: pulse), speed: speed, output: motors)
        }
        func expect(_ m: MotorMixer, _ t: Double, _ want: Levels, _ why: String) throws {
            try m.step(t); try need(motors.last == want, "\(why): \(motors.last ?? [])")
        }
        var m = make()
        try expect(m, 0, [10000, 0, 0, 0], "left lane starts alone")
        try expect(m, 0.25, [10000, 8000, 12700, 6000], "four simultaneous parts")
        try expect(m, 0.35, [10000, 8000, 0, 6000], "drum rest preserves others")
        try expect(m, 0.6, [0, 8000, 0, 6000], "one ending does not silence another")
        m.silence(); try need(motors.last == silentLevels, "pause"); m.restore()
        try expect(m, 0.6, [0, 8000, 0, 6000], "resume")
        try expect(m, 2, silentLevels, "end")
        motors.fail = true; m = make()
        try need(rejects { try m.step(0) }, "send failure is reported"); motors.fail = false
        for speed in [0.5, 1, 2] {
            motors.last = nil
            let c = MidiSyncCursor(song: song, output: nil, vibration: make(false, speed), speed: speed, offset: 0.13)
            try c.step(0.129); try need(motors.last == nil, "offset holds all motors")
            try c.step(0.13); try need(motors.last == [10000, 0, 0, 0], "offset start")
            try need(abs(c.nextElapsed - (0.13 + 0.1 / speed)) < 1e-8, "next onset deadline")
            try c.step(0.13 + 0.25 / speed); try need(motors.last == [10000, 8000, 12700, 6000], "offset on every motor")
            try c.silence(); try c.restore(); try c.step(0.13 + 0.25 / speed)
            try need(motors.last == [10000, 8000, 12700, 6000], "routed resume")
            try c.step(0.14 + 2 / speed); try need(c.complete && motors.last == silentLevels, "routed completion")
        }
        routes[1].motor = 0; routes[2].motor = -1; routes[3].motor = -1; m = make()
        try expect(m, 0.25, [8000, 0, 0, 0], "shared motor uses the highest note")
        try expect(m, 1.1, silentLevels, "shared motor releases")
        routes[1].motor = 1
        for speed in [0.5, 1, 2] {
            m = make(true, speed); try m.step(0.101)
            try need(m.nextTime > 0.101 && m.nextTime <= 0.15, "next wake")
            try expect(m, 0.105, [PulseTiming.gate(0.105 / speed, MidiSong.frequency(60, 4), 0.5) ? 10000 : 0,
                                  PulseTiming.gate(0.005 / speed, MidiSong.frequency(67, 4), 0.5) ? 8000 : 0, 0, 0], "independent pulse phase")
        }
        song.parts = [MidiPart(track: -1)] + routes.map { $0.part }
        try need(MotorAssignment.defaults(song, triggers: true).map { $0.motor } == [0, 1, 2, 3], "defaults with triggers")
        try need(MotorAssignment.defaults(song, triggers: false).map { $0.motor } == [0, 1, 0, 1], "defaults without triggers")
        try need(MotorAssignment.defaults(MidiSong(), triggers: false).isEmpty, "empty defaults")
    }

    static func single() throws {
        var song = MidiSong(); song.duration = 2
        song.tones = [MidiTone(start: 0.5, end: 0.6, pitch: 60, velocity: 127)]
        let motors = FakeMotors(), driver = PulseDriver(output: motors)
        let v = SinglePartVibration(slices: song.build(MidiPart(track: -1)), mode: 1, strength: 1000, pulse: PulseSettings(), speed: 1, output: motors, driver: driver)
        try v.step(0); try need(motors.last == silentLevels && v.nextTime == 0.5, "initial rest")
        try v.step(0.55); try need(motors.last == [1000, 0, 0, 0], "note starts")
        try v.step(0.9); try need(motors.last == silentLevels, "rest stops note")
        var pulse = PulseSettings(); pulse.enabled = true
        let p = SinglePartVibration(slices: song.build(MidiPart(track: -1)), mode: 6, strength: 1000, pulse: pulse, speed: 1, output: motors, driver: driver)
        let before = motors.sends
        try p.step(0.5)
        try need(until { motors.sends >= before + 4 }, "pulsed note toggles: \(driver.diagnostics)")
        try need(until { driver.takeError().isEmpty && motors.last == silentLevels }, "pulse ends")
        p.silence()
    }

    static func playback() throws {
        var song = MidiSong(); song.duration = 60
        song.tones = [MidiTone(start: 0, end: 60, pitch: 60, velocity: 127)]
        song.messages = [MidiMessage(time: 0, status: 144, data1: 60, data2: 127)]
        let routes = [MotorAssignment(part: MidiPart(track: 0), motor: 0)]
        let motors = FakeMotors()
        func make(_ sound: FakeSound) -> MidiPlayback {
            MidiPlayback(song: song, output: sound, vibration: MotorMixer(song: song, assignments: routes, strength: 100, pulse: PulseSettings(), speed: 1, output: motors), speed: 1, offset: 0)
        }
        let sound = FakeSound(), p = make(sound)
        p.start()
        try need(until { motors.last == [100, 0, 0, 0] }, "worker drives motors")
        try p.togglePause()
        let at = p.position, count = sound.sent.count
        usleep(30000)
        try need(p.paused && p.position == at && sound.sent.count == count && motors.last == silentLevels, "pause freezes the clock")
        try p.togglePause()
        try need(until { motors.last == [100, 0, 0, 0] && p.position > at }, "resume")
        p.dispose(); p.dispose()
        try need(sound.closed && motors.last == silentLevels, "stop silences and closes")
        let bad = FakeSound(); bad.fail = true
        let q = make(bad); q.start()
        try need(until { q.complete } && q.error.contains("injected"), "sound failure is reported")
        q.dispose()
        make(FakeSound()).dispose()
    }

    static func driver() throws {
        let motors = FakeMotors(), d = PulseDriver(output: motors)
        try need(!d.start([1, 0, 0, 0], hz: .nan, duty: 0.5, seconds: 1) && !d.start([1, 0, 0, 0], hz: 5, duty: 1, seconds: 1), "invalid pulse")
        try need(d.start([9, 0, 0, 0], hz: 50, duty: 0.5, seconds: 0.2), "start")
        try need(until { motors.last == silentLevels && motors.sends >= 10 }, "gates and ends: \(d.diagnostics)")
        try need(d.start([9, 0, 0, 0], hz: 1, duty: 0.9, seconds: 5), "restart")
        d.stop(); usleep(20000)
        try need(motors.last == silentLevels, "stop")
        try need(d.start([9, 0, 0, 0], hz: 50, duty: 0.5, seconds: 5), "start before failure")
        motors.fail = true
        try need(until { !d.takeError().isEmpty }, "failure is reported")
        motors.fail = false
        try need(d.startAudio(AudioSignal(frames: [Float](repeating: 0.5, count: 50), duration: 0.1), mode: 2, strength: 1000), "audio start")
        try need(until { motors.last == [0, 500, 0, 0] }, "waveform reaches the motor")
        try need(until { d.audioPosition == nil && motors.last == silentLevels }, "waveform ends")
    }

    private final class FakePad: GipTransport, @unchecked Sendable {
        private let lock = NSLock(), incoming = DispatchSemaphore(value: 0)
        private var inbox: [Data] = [], _out: [[UInt8]] = [], stopped = false
        var delay = 0.0, broken = false
        var out: [[UInt8]] { lock.lock(); defer { lock.unlock() }; return _out }
        func send(_ b: [UInt8]) { lock.lock(); inbox.append(Data(b)); lock.unlock(); incoming.signal() }
        func write(_ d: Data) throws {
            if broken { throw AppError("unplugged") }
            if delay > 0 { usleep(UInt32(delay * 1e6)) }
            lock.lock(); _out.append([UInt8](d)); lock.unlock()
        }
        func read() throws -> Data {
            incoming.wait()
            lock.lock(); defer { lock.unlock() }
            if stopped { throw AppError("aborted") }
            return inbox.removeFirst()
        }
        func abort() { lock.lock(); stopped = true; lock.unlock(); incoming.signal() }
    }

    static func gip() throws {
        try need(GipPacket.rumble([65535, 0, 1, 32768]) == [9, 0, 0, 9, 0, 15, 1, 50, 100, 0, 255, 0, 0], "motor order and scale")
        let pad = FakePad(), s = GipSession(transport: pad)
        try need(until { pad.out.count >= 4 }, "start packets")
        try need(pad.out[..<4].map { $0[0] } == [5, 10, 6, 9] && pad.out[..<4].map { $0[2] } == [1, 2, 3, 4], "start order and sequence")
        try need(s.set([65535, 0, 0, 0]) && until { pad.out.last?[8] == 100 }, "levels are sent")
        let count = pad.out.count
        _ = s.set([65535, 0, 0, 0]); usleep(20000)
        try need(pad.out.count == count, "no repeats")
        pad.send([7, 0x30, 42, 2, 1, 0x5B])
        try need(until { pad.out.contains([1, 0x20, 42, 9, 0, 7, 0x20, 2, 0, 0, 0, 0, 0]) }, "acknowledgement")
        pad.send([2, 0x20, 1, 28] + [UInt8](repeating: 0, count: 28))
        try need(until { pad.out.filter { $0[0] == 5 }.count == 2 && pad.out.last?[0] == 9 && pad.out.last?[8] == 100 }, "restart resumes the levels")
        pad.send([]); pad.send([1]); pad.send([255, 255, 255, 255, 255])
        // A slow pad must get the newest level, not a backlog.
        pad.delay = 0.01
        let before = pad.out.count
        for i in 1...200 { _ = s.set([i * 300, 0, 0, 0]); usleep(500) }
        try need(until { pad.out.last?[8] == UInt8(60000 * 100 / 65535) }, "newest level wins")
        try need(pad.out.count - before < 60, "backlog \(pad.out.count - before)")
        pad.delay = 0
        // The pad stops on its own, so a held note is renewed.
        let held = pad.out.count
        usleep(2_300_000)
        try need(pad.out.count == held + 1 && pad.out.last?[8] == 91, "long notes are renewed")
        s.close(); s.close()
        try need(pad.out.last.map { Array($0[6...9]) } == [0, 0, 0, 0], "close stops the motors")
        try need(!s.set([1, 1, 1, 1]) && !s.healthy, "closed")
        let gone = FakePad(), t = GipSession(transport: gone)
        gone.broken = true
        _ = t.set([9999, 0, 0, 0])
        try need(until { !t.healthy } && !t.set([1, 0, 0, 0]) && t.report.contains("unplugged"), "unplugging is reported")
        t.close()
    }

    /// A motor hum: spin rate with harmonics, mains hum and noise.
    private static func hum(_ hz: Double, _ level: Double, noise: Double, harmonics: [Double], seed: UInt64) -> [Float] {
        var r = seed
        func random() -> Double { r = r &* 6364136223846793005 &+ 1442695040888963407; return Double(r >> 33) / Double(1 << 30) - 1 }
        return (0..<24000).map { i in
            let t = Double(i) / 48000
            var v = 0.004 * sin(2 * .pi * 50 * t) + 0.002 * sin(2 * .pi * 100 * t) + noise * random()
            for (h, a) in harmonics.enumerated() { v += level * a * sin(2 * .pi * hz * Double(h + 1) * t + Double(h)) }
            return Float(v)
        }
    }

    static func tuning() throws {
        // Weak fundamental, strong fundamental, and strong even harmonic must all give the spin rate.
        for (n, harmonics) in [[0.2, 1, 0.6, 0.4], [1, 0.5, 0.3, 0.1], [0.5, 1, 0.2, 0.7, 0.1, 0.3]].enumerated() {
            let room = HumAnalyzer.spectrum(hum(0, 0, noise: 0.002, harmonics: [], seed: 9), sampleRate: 48000)
            var takes: [(percent: Int, spectrum: HumAnalyzer.Spectrum)] = [], truth: [Int: Double] = [:]
            for p in stride(from: 100, through: 15, by: -5) {
                let hz = p >= 30 ? 40 + 1.7 * Double(p) : 0 // stalls below 30 %
                truth[p] = hz
                takes.append((p, HumAnalyzer.spectrum(hum(hz, p >= 30 ? 0.01 : 0, noise: 0.002, harmonics: harmonics, seed: UInt64(p)), sampleRate: 48000)))
            }
            let fit = HumAnalyzer.fit(takes, noise: room)
            guard let t = HumAnalyzer.tuning(fit) else { throw AppError("no tuning \(n) \(fit)") }
            for q in t.points { try need(truth[q.percent]! > 0 && abs(q.hz / truth[q.percent]! - 1) < 0.02, "shape \(n): \(q) vs \(truth[q.percent]!)") }
            try need(t.points.count >= 13 && t.points.map { $0.percent } == t.points.map { $0.percent }.sorted(), "points \(t.points.count)")
        }
        let silent = HumAnalyzer.spectrum(hum(0, 0, noise: 0.002, harmonics: [], seed: 4), sampleRate: 48000)
        let nothing = stride(from: 100, through: 15, by: -5).map { p in
            (percent: p, spectrum: HumAnalyzer.spectrum(hum(0, 0, noise: 0.002, harmonics: [], seed: UInt64(p + 1000)), sampleRate: 48000))
        }
        try need(HumAnalyzer.tuning(HumAnalyzer.fit(nothing, noise: silent)) == nil, "room noise is not a tuning")

        let motor = MotorTuning(points: [.init(percent: 30, hz: 90, loudness: 0.3), .init(percent: 60, hz: 140, loudness: 1), .init(percent: 100, hz: 200, loudness: 0.6)])
        try need(motor.level(for: 140) == MotorTuning.level(percent: 60) && motor.level(for: 280) == motor.level(for: 140), "level and octave folding")
        try need(GipPacket.rumble([0, 0, MotorTuning.level(percent: 60), 0])[6] == 60 && GipPacket.rumble([0, 0, MotorTuning.level(percent: 37), 0])[6] == 37, "exact steps")
        let scale = [60, 62, 64, 65, 67, 69, 71, 72]
        let voice = TunedVoice(motors: [2: motor], notes: scale.map { ($0, 1) })
        try need(voice.coverage == 1, "an octave fits \(voice.shift) \(voice.coverage)")
        let levels = scale.map { voice.level(motor: 2, pitch: $0)! }
        try need(levels == levels.sorted() && Set(levels).count == 8 && voice.level(motor: 3, pitch: 60) == nil, "scale rises \(levels)")

        let song = Score.song(try Score.parse("C4 C4:0.5 D4"))
        try need(song.duration == 2.5 && song.tones.count == 3 && Score.key(62) == 1 && Score.key(61) == -1, "score as song")
        var s = MidiSong(); s.duration = 3
        s.tones = [MidiTone(start: 0, end: 1, pitch: 64, velocity: 50), MidiTone(start: 1, end: 2, pitch: 64, velocity: 50),
                   MidiTone(start: 0.5, end: 0.7, pitch: 50, velocity: 90)]
        try need(MidiSong.slices(s.tones, duration: 3).filter { $0.onset && $0.pitch == 64 }.count == 2, "a held note is one onset")
        let motors = FakeMotors(), want = voice.level(motor: 2, pitch: 64)!
        let m = MotorMixer(song: s, assignments: [MotorAssignment(part: MidiPart(track: 0), motor: 2)], strength: 1000,
                           pulse: PulseSettings(enabled: true), speed: 1, output: motors, voice: voice)
        for (t, v) in [(0, 65535), (0.034, 65535), (0.036, want), (0.6, want), (0.939, want), (0.95, 0), (1, want), (1.99, want), (2.1, 0)] as [(Double, Int)] {
            try m.step(t)
            try need(motors.last == [0, 0, v, 0], "tuned \(t): \(motors.last ?? [])")
            try need(m.nextTime > t, "deadline after \(t)")
        }
    }

    static func audio() throws {
        var r = AudioReducer(sampleRate: 16000)
        for i in 0..<16000 { r.add(i < 8000 ? 0.6 * sin(2 * .pi * 80 * Double(i) / 16000) : 0) }
        let s = r.finish()
        try need(s.frames.count == AudioSignal.rate && abs(s.duration - 1) < 1e-4, "duration \(s.frames.count)")
        try need(s.frames[..<250].map(abs).max()! > 0.9 && abs(s.frames.last!) < 1e-5, "level and silent tail")
        try need(AudioSignal.motorValue(-0.5, 60000) == 0 && AudioSignal.motorValue(0.5, 60000) == 30000, "half wave")
        func peak(_ hz: Double) -> Float {
            // Compare against a full-scale low tone in the same file to undo normalization.
            var r = AudioReducer(sampleRate: 44100)
            for i in 0..<88200 { r.add(sin(2 * .pi * (i < 44100 ? 40 : hz) * Double(i) / 44100)) }
            return r.finish().frames[550...].map(abs).max()!
        }
        try need(peak(2000) < 0.05, "high frequencies suppressed")
    }
}
