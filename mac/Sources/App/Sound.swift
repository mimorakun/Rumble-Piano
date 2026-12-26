import AVFoundation
import AudioToolbox

/// General MIDI playback through the sound bank built into macOS.
final class SystemSynth: MidiOutput {
    private let engine = AVAudioEngine()
    private let synth: AVAudioUnitMIDIInstrument
    private var observer: NSObjectProtocol?

    init() throws {
        synth = AVAudioUnitMIDIInstrument(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_MusicDevice, componentSubType: kAudioUnitSubType_DLSSynth,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        engine.attach(synth)
        engine.connect(synth, to: engine.mainMixerNode, format: nil)
        engine.prepare()
        do { try engine.start() } catch {
            throw AppError("macOSの内蔵音源を使用できません（\(error.localizedDescription)）。「MIDIの音を鳴らす」をOFFにすると振動のみで再生できます。")
        }
        // Keep playing when headphones are plugged in or the output device changes.
        let engine = self.engine
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
            if !engine.isRunning { try? engine.start() }
        }
        for ch in 0..<16 as Range<UInt8> {
            try raw(176 | ch, 121, 0)
            try raw(176 | ch, 0, 0)
            try raw(176 | ch, 32, 0)
            try raw(192 | ch, 0, 0)
            try raw(176 | ch, 7, 100)
            try raw(176 | ch, 10, 64)
            try raw(224 | ch, 0, 64)
        }
    }

    private func raw(_ status: UInt8, _ a: UInt8, _ b: UInt8) throws {
        let error = MusicDeviceMIDIEvent(synth.audioUnit, UInt32(status), UInt32(a), UInt32(b), 0)
        if error != noErr { throw AppError("内蔵音源へのMIDI送信に失敗しました（エラー \(error)）。") }
    }

    func send(_ m: MidiMessage) throws { try raw(m.status, m.data1, m.data2) }

    func reset() throws {
        for ch in 0..<16 as Range<UInt8> {
            try raw(176 | ch, 64, 0)
            try raw(176 | ch, 123, 0)
            try raw(176 | ch, 120, 0)
        }
    }

    func close() {
        if let observer = observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.stop()
    }
}

enum AudioLoader {
    static func load(_ url: URL) throws -> AudioSignal {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        try need(size <= 128 * 1024 * 1024, "音声ファイルは128MB以内にしてください。")
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw AppError("この音声を読み込めません: \(error.localizedDescription)") }
        let format = file.processingFormat
        try need(file.length > 0, "音声が入っていません。")
        try need(Double(file.length) / format.sampleRate <= 600, "音声は10分以内にしてください。")
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65536) else { throw AppError("音声の読み込みに失敗しました。") }
        var reducer = AudioReducer(sampleRate: format.sampleRate)
        let channels = Int(format.channelCount)
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            for i in 0..<Int(buffer.frameLength) {
                var mono = 0.0
                for c in 0..<channels { mono += Double(data[c][i * buffer.stride]) / Double(channels) }
                reducer.add(mono)
            }
        }
        return reducer.finish()
    }
}

/// Checks that need macOS frameworks. No sound reaches the speakers and no motor runs.
enum MacTests {
    static func run() -> Bool {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RumblePiano-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try writeTone(url)
            let s = try AudioLoader.load(url)
            try need(s.duration > 0.9 && s.duration < 1.3, "AAC duration \(s.duration)")
            try need((s.frames.max() ?? 0) > 0.8, "AAC level")
            print("PASS  macOSでの音声デコード（AAC）")
        } catch { print("FAIL  macOSでの音声デコード: \(error.localizedDescription)"); return false }
        do {
            // Render offline so the GM synth can be checked without an audio device.
            let peak = try renderNote()
            try need(peak > 0.001, "silent output")
            print("PASS  内蔵GM音源の発音（ピーク \(peak)）")
        } catch { print("FAIL  内蔵GM音源の発音: \(error.localizedDescription)"); return false }
        // Informational: a Mac without an output device can still use vibration only.
        do {
            let synth = try SystemSynth()
            try synth.reset(); synth.close()
            print("INFO  音声出力の開始: OK")
        } catch { print("INFO  音声出力の開始: \(error.localizedDescription)") }
        return true
    }

    /// Reports how late 5 ms waits end on a worker thread like the ones used for playback.
    static func timing() {
        let done = DispatchSemaphore(value: 0)
        startTimingThread("Timing test") {
            let wake = WakeEvent()
            var late: [Double] = []
            for _ in 0..<200 {
                let target = monotonicNow() + 0.005
                PulseTiming.wait(until: target, wake)
                late.append((monotonicNow() - target) * 1000)
            }
            late.sort()
            print(String(format: "INFO  5ms待機の遅れ: 中央値 %.3fms / 95%% %.3fms / 最大 %.3fms", late[100], late[190], late[199]))
            done.signal()
        }
        done.wait()
    }

    private static func writeTone(_ url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100.0, AVNumberOfChannelsKey: 1])
        guard let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100), let d = b.floatChannelData else { throw AppError("buffer") }
        b.frameLength = 44100
        for i in 0..<44100 { d[0][i] = Float(0.6 * sin(2 * Double.pi * 80 * Double(i) / 44100)) }
        try file.write(from: b)
    }

    private static func renderNote() throws -> Float {
        let engine = AVAudioEngine()
        let synth = AVAudioUnitMIDIInstrument(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_MusicDevice, componentSubType: kAudioUnitSubType_DLSSynth,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2) else { throw AppError("format") }
        engine.attach(synth)
        engine.connect(synth, to: engine.mainMixerNode, format: nil)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try engine.start()
        defer { engine.stop() }
        guard let b = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else { throw AppError("buffer") }
        try need(MusicDeviceMIDIEvent(synth.audioUnit, 192, 40, 0, 0) == noErr, "program change")
        try need(MusicDeviceMIDIEvent(synth.audioUnit, 144, 60, 100, 0) == noErr, "note on")
        var peak: Float = 0
        for _ in 0..<20 {
            guard try engine.renderOffline(4096, to: b) == .success, let d = b.floatChannelData else { throw AppError("render") }
            for i in 0..<Int(b.frameLength) { peak = max(peak, abs(d[0][i])) }
        }
        return peak
    }
}
