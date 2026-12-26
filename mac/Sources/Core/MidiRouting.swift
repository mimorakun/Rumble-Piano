import Foundation

/// motor: -1 none, 0 left, 1 right, 2 left trigger, 3 right trigger.
struct MotorAssignment {
    var part: MidiPart
    var motor: Int
    static let names = ["振動なし", "左モーター", "右モーター", "左トリガー", "右トリガー"]
    static func defaults(_ song: MidiSong, triggers: Bool) -> [MotorAssignment] {
        song.parts.dropFirst().enumerated().map { MotorAssignment(part: $1, motor: $0 % (triggers ? 4 : 2)) }
    }
}

protocol MidiVibration: AnyObject {
    func step(_ songTime: Double) throws
    func silence()
    func restore()
    var nextTime: Double { get }
    var pitch: Int { get }
}

struct PulseSettings { var enabled = false; var divisor = 4; var duty = 0.5 }

/// One owner writes all four motors together, so a rest in one part cannot stop another.
final class MotorMixer: MidiVibration {
    private let lanes: [[MidiSlice]]
    private var indices = [-1, -1, -1, -1]
    private var previous: Levels?
    private let strength: Int, pulse: PulseSettings, speed: Double, output: MotorOutput, voice: TunedVoice?
    private(set) var nextTime = Double.infinity
    private(set) var pitch = -1

    init(song: MidiSong, assignments: [MotorAssignment], strength: Int, pulse: PulseSettings, speed: Double, output: MotorOutput,
         voice: TunedVoice? = nil) {
        self.strength = strength; self.pulse = pulse; self.speed = speed; self.output = output; self.voice = voice
        lanes = (0..<4).map { motor in
            let keys = Set(assignments.filter { $0.motor == motor }.map { $0.part.key })
            return MidiSong.slices(song.tones.filter { keys.contains($0.track * 16 + $0.channel) }, duration: song.duration)
        }
    }

    func step(_ t: Double) throws {
        var levels = silentLevels
        nextTime = .infinity; pitch = -1
        for m in 0..<4 {
            let list = lanes[m]
            while indices[m] + 1 < list.count && list[indices[m] + 1].start <= t { indices[m] += 1 }
            guard indices[m] >= 0 else {
                if let first = list.first { nextTime = min(nextTime, first.start) }
                continue
            }
            let slice = list[indices[m]]
            if t >= slice.end { continue }
            nextTime = min(nextTime, slice.end)
            if slice.pitch < 0 { continue }
            pitch = max(pitch, slice.pitch)
            var value = strength * slice.velocity / 127
            if let tuned = voice?.level(motor: m, pitch: slice.pitch) {
                levels[m] = strength > 0 ? hum(tuned, list, indices[m], t) : 0
                continue
            }
            if pulse.enabled {
                let hz = MidiSong.frequency(slice.pitch, pulse.divisor)
                let edge = PulseTiming.edge((t - slice.start) / speed, hz, pulse.duty)
                if edge & 1 != 0 { value = 0 }
                nextTime = min(nextTime, slice.start + PulseTiming.nextSeconds(edge, hz, pulse.duty) * speed)
            }
            levels[m] = value
        }
        if previous != levels {
            guard output.send(levels) else { throw AppError("モーターへの送信に失敗しました。接続を確認してください。") }
            previous = levels
        }
    }

    /// Level for a tuned motor: full power to get it spinning, then the level of the note.
    private func hum(_ level: Int, _ list: [MidiSlice], _ i: Int, _ t: Double) -> Int {
        let slice = list[i], before = i > 0 ? list[i - 1] : nil
        let rest = before.map { $0.pitch < 0 ? ($0.end - $0.start) / speed : 0 } ?? .infinity
        if rest >= 0.1 {
            let spinning = slice.start + TunedVoice.kick * speed
            if t < spinning { nextTime = min(nextTime, spinning); return 65535 }
        }
        // Let the motor drop briefly between repeated notes, or they would merge into one.
        if i + 1 < list.count, list[i + 1].onset, list[i + 1].pitch == slice.pitch {
            let release = slice.end - min(TunedVoice.releaseGap * speed, (slice.end - slice.start) * 0.3)
            if t >= release { return 0 }
            nextTime = min(nextTime, release)
        }
        return level
    }

    func silence() { output.silence(); previous = nil; pitch = -1 }
    func restore() { indices = [-1, -1, -1, -1]; previous = nil }
}

/// Vibrates one selected part on the motors chosen in the main window.
final class SinglePartVibration: MidiVibration {
    private let slices: [MidiSlice]
    private let mode, strength: Int, pulse: PulseSettings, speed: Double
    private let output: MotorOutput, driver: PulseDriver
    private var index = -1, ended = false
    private(set) var nextTime = 0.0

    init(slices: [MidiSlice], mode: Int, strength: Int, pulse: PulseSettings, speed: Double, output: MotorOutput, driver: PulseDriver) {
        self.slices = slices; self.mode = mode; self.strength = strength; self.pulse = pulse
        self.speed = speed; self.output = output; self.driver = driver
    }

    var pitch: Int { slices.indices.contains(index) && !ended ? slices[index].pitch : -1 }

    func step(_ t: Double) throws {
        var next = index
        while next + 1 < slices.count && slices[next + 1].start <= t { next += 1 }
        nextTime = next + 1 < slices.count ? slices[next + 1].start : .infinity
        guard next != index else { return }
        index = next
        let s = slices[next]
        if s.pitch < 0 { driver.stop(); return }
        let level = strength * s.velocity / 127
        let v = MotorLevels.route(mode, level, level, level, level)
        let ok = pulse.enabled
            ? driver.start(v, hz: MidiSong.frequency(s.pitch, pulse.divisor), duty: pulse.duty,
                           seconds: max(0.001, (s.end - t) / speed))
            : output.send(v)
        if !ok { throw AppError("振動を送信できません。接続を確認してください。") }
    }

    func silence() { driver.stop(); ended = true }
    func restore() { index = -1; ended = false }
}
