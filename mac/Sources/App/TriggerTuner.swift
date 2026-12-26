import AVFoundation

/// Collects microphone samples.
private final class MicRecorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var samples: [Float] = []
    private(set) var sampleRate = 48000.0

    func start() throws {
        let input = engine.inputNode, format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AppError("マイクが見つかりません。") }
        sampleRate = format.sampleRate
        install(input, format)
        engine.prepare()
        do { try engine.start() } catch { throw AppError("マイクを開始できません（\(error.localizedDescription)）。") }
    }

    private func install(_ input: AVAudioInputNode, _ format: AVAudioFormat) {
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable [weak self] buffer, _ in
            guard let self = self, let data = buffer.floatChannelData else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            self.samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
        }
    }

    func clear() { lock.lock(); samples.removeAll(keepingCapacity: true); lock.unlock() }
    func take() -> [Float] { lock.lock(); defer { lock.unlock() }; return samples }
    func stop() { engine.inputNode.removeTap(onBus: 0); engine.stop() }
}

/// Runs each trigger through its levels, listens, and works out which level plays which pitch.
enum TriggerTuner {
    struct Outcome { var motors: [Int: MotorTuning]; var log: String }
    static let levels = Array(stride(from: 100, through: 15, by: -5))
    static let names = [2: "左トリガー", 3: "右トリガー"]

    static func allowMicrophone() async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw AppError("マイクを使えません。「システム設定」→「プライバシーとセキュリティ」→「マイク」で Rumble Piano を許可してください。")
        }
    }

    /// `drive` sets one motor's level and returns false when the pad is gone.
    static func run(drive: @escaping @Sendable (Int, Int) -> Bool, progress: @escaping @Sendable (Double, String) -> Void) async throws -> Outcome {
        let mic = MicRecorder()
        try mic.start()
        defer { mic.stop(); _ = drive(2, 0) }
        func pause(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        func listen(_ seconds: Double) async throws -> HumAnalyzer.Spectrum {
            mic.clear()
            try await pause(seconds)
            return HumAnalyzer.spectrum(mic.take(), sampleRate: mic.sampleRate)
        }
        progress(0, "周りの音を測定中…静かにしてください")
        try await pause(0.6)
        let room = try await listen(0.8)
        guard room.power > 0 else { throw AppError("マイクから音が届きません。入力デバイスと音量を確認してください。") }
        var outcome = Outcome(motors: [:], log: "")
        for (n, motor) in [2, 3].enumerated() {
            var takes: [(percent: Int, spectrum: HumAnalyzer.Spectrum)] = []
            for (i, percent) in levels.enumerated() {
                progress((Double(n) + Double(i) / Double(levels.count)) / 2, "\(names[motor]!)を測定中… 強さ \(percent)%")
                guard drive(motor, MotorTuning.level(percent: Double(percent))) else { throw AppError("パッドとの接続が切れました。") }
                try await pause(i == 0 ? 0.7 : 0.3)
                takes.append((percent, try await listen(0.5)))
            }
            _ = drive(motor, 0)
            try await pause(0.4)
            let fit = HumAnalyzer.fit(takes, noise: room), tuning = HumAnalyzer.tuning(fit)
            outcome.log += "\(names[motor]!): " + (tuning == nil ? "読み取れず" : "OK") + "\n"
            for (p, c) in zip(fit.points, fit.confidence) {
                outcome.log += String(format: "  %3d%% %4.0f Hz 音量 %.2f 確度 %.1f\n", p.percent, p.hz, p.loudness, c)
            }
            if let tuning = tuning { outcome.motors[motor] = tuning }
        }
        return outcome
    }
}
