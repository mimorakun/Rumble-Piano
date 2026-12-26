import Foundation

protocol MidiOutput: AnyObject {
    func send(_ m: MidiMessage) throws
    /// Turns off every sounding or sustained note.
    func reset() throws
    func close()
}

/// All event times use the parsed tempo map and one elapsed-time clock.
final class MidiSyncCursor {
    private let song: MidiSong, output: MidiOutput?, vibration: MidiVibration
    private let speed, offset, lead: Double
    private var messageIndex = 0, vibrationEnded = false
    private(set) var audioTime = 0.0, vibrationTime = 0.0, complete = false
    var pitch: Int { vibrationEnded ? -1 : vibration.pitch }

    /// offset > 0 delays vibration, offset < 0 delays sound.
    init(song: MidiSong, output: MidiOutput?, vibration: MidiVibration, speed: Double, offset: Double) {
        self.song = song; self.output = output; self.vibration = vibration
        self.speed = speed; self.offset = offset; lead = max(0, -offset)
    }

    func step(_ elapsed: Double) throws {
        audioTime = (elapsed - lead) * speed
        vibrationTime = (elapsed - lead - offset) * speed
        while messageIndex < song.messages.count && song.messages[messageIndex].time <= audioTime {
            try output?.send(song.messages[messageIndex])
            messageIndex += 1
        }
        if vibrationTime >= song.duration {
            if !vibrationEnded { vibration.silence(); vibrationEnded = true }
        } else if vibrationTime >= 0 { try vibration.step(vibrationTime) }
        complete = audioTime >= song.duration && vibrationTime >= song.duration
    }

    var nextElapsed: Double {
        let audio = messageIndex < song.messages.count ? song.messages[messageIndex].time : song.duration
        let nextAudio = audioTime < song.duration ? lead + audio / speed : .infinity
        let nextVibration = vibrationTime < 0 ? lead + offset
            : vibrationEnded ? .infinity : lead + offset + min(song.duration, vibration.nextTime) / speed
        return min(nextAudio, nextVibration)
    }

    func silence() throws { defer { vibration.silence() }; try output?.reset() }

    /// Restores controller/program state in source order without replaying past notes.
    func restore() throws {
        if let output = output {
            for m in song.messages[..<messageIndex] where m.kind != 128 && m.kind != 144 { try output.send(m) }
            for n in song.tones where n.start <= audioTime && n.end > audioTime {
                try output.send(MidiMessage(time: 0, status: 144 | UInt8(n.channel), data1: UInt8(n.pitch), data2: UInt8(n.velocity)))
            }
        }
        vibrationEnded = false
        vibration.restore()
    }
}

final class MidiPlayback: @unchecked Sendable {
    private let lock = NSLock(), wake = WakeEvent(), finished = DispatchSemaphore(value: 0)
    private let cursor: MidiSyncCursor, output: MidiOutput?
    private var accumulated = 0.0, startedAt: Double?
    private var threadStarted = false, stopped = false, disposed = false
    private var _paused = false, _complete = false, _error = ""

    init(song: MidiSong, output: MidiOutput?, vibration: MidiVibration, speed: Double, offset: Double) {
        self.output = output
        cursor = MidiSyncCursor(song: song, output: output, vibration: vibration, speed: speed, offset: offset)
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }
    private var elapsed: Double { accumulated + (startedAt.map { monotonicNow() - $0 } ?? 0) }
    private func stopClock() { accumulated = elapsed; startedAt = nil }

    var paused: Bool { locked { _paused } }
    var complete: Bool { locked { _complete } }
    var error: String { locked { _error } }
    var position: Double { locked { max(0, cursor.audioTime) } }
    var pitch: Int { locked { cursor.pitch } }

    func start() {
        locked {
            guard !threadStarted, !disposed else { return }
            threadStarted = true
            startedAt = monotonicNow()
        }
        let thread = Thread { [self] in loop(); finished.signal() }
        thread.name = "MIDI sound and vibration"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func togglePause() throws {
        try locked {
            if stopped || _complete { return }
            if _paused { try cursor.restore(); _paused = false; startedAt = monotonicNow() }
            else { stopClock(); _paused = true; try cursor.silence() }
            wake.set()
        }
    }

    private func loop() {
        while true {
            var target: Double?
            let done: Bool = locked {
                if stopped || _complete { return true }
                if _paused { return false }
                do {
                    try cursor.step(elapsed)
                    if cursor.complete { try cursor.silence(); _complete = true; return true }
                    let now = monotonicNow()
                    target = now + max(0, min(0.01, cursor.nextElapsed - elapsed))
                    return false
                } catch {
                    _error = error.localizedDescription
                    try? cursor.silence()
                    _complete = true
                    return true
                }
            }
            if done { return }
            PulseTiming.wait(until: target, wake)
        }
    }

    /// Stops the worker, silences both outputs and closes the sound device.
    func dispose() {
        let join: Bool? = locked {
            if disposed { return nil }
            disposed = true; stopped = true
            stopClock()
            return threadStarted
        }
        guard let join = join else { return }
        wake.set()
        if join { finished.wait() }
        try? cursor.silence()
        output?.close()
    }
}
