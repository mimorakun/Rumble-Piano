import AppKit
import GameController
import UniformTypeIdentifiers

/// Sends Escape and piano keys to the controller before any control sees them.
final class PianoNSWindow: NSWindow {
    var onKey: (NSEvent) -> Bool = { _ in false }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown || event.type == .keyUp, onKey(event) { return }
        super.sendEvent(event)
    }
}

@MainActor
final class PianoController: NSObject, NSWindowDelegate {
    private enum Playing { case none, manual(until: Double), score, midi, audio, tuning }

    let window: PianoNSWindow
    private let pad = Pad.shared
    private let driver = PulseDriver(output: Pad.shared)
    private let root = CanvasView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
    private var timer: Timer?
    private var activity: NSObjectProtocol?

    // Loaded material
    private var midi: MidiSong?, midiName = "", audio: AudioSignal?, loading = false
    private var routes: [MotorAssignment] = [], useRoutes = true, routesEdited = false
    // Playback state
    private var playing = Playing.none
    private var playback: MidiPlayback?
    private var notes: [ScoreNote] = [], noteIndex = 0, noteStart = 0.0, scoreEpoch = 0.0, resting = false
    private var calibration = Calibration()
    /// The song being played by `playback`; also used for text scores on tuned triggers.
    private var playingSong: MidiSong?
    private var tunings: [Int: MotorTuning] = [:], tuneTask: Task<Void, Never>?, tuneLog = ""
    private var voiceNote = ""
    private var padList: [PadChoice] = []
    private var usbSeen: Set<UInt64> = [], usbShown: Set<UInt64> = []
    private var usbTimer: Timer?

    // Controls
    private var devices, songs, parts, motor, octave, tuneNote: Popup!
    private var tempo, offset, duty: NumberField!
    private var tune: [NumberField] = []
    private var pulse, sound, swap, hum: CheckBox!
    private var playButton, pauseButton, midiButton, audioButton, routeButton, tuneButton: ActionButton!
    private let power = NSSlider(value: 65, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let editor = NSTextView()
    private let progress = NSProgressIndicator()
    private var keys: [PianoKey] = []
    private var status, now, stats, tempoUnit, info, powerText, tuneInfo: NSTextField!

    override init() {
        window = PianoNSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                               styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Rumble Piano 4.3 for Mac"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .pianoBack
        window.isReleasedWhenClosed = false
        window.contentView = root
        window.delegate = self
        window.onKey = { [weak self] in self?.key($0) ?? false }
        build()
        if let text = try? String(contentsOf: Self.calibrationURL, encoding: .utf8), let c = Calibration(text: text) { calibration = c }
        loadTune()
        chooseSong(0)
        songs.selectItem(at: 0)
        window.center()

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(padsChanged), name: .GCControllerDidConnect, object: nil)
        center.addObserver(self, selector: #selector(padsChanged), name: .GCControllerDidDisconnect, object: nil)
        center.addObserver(self, selector: #selector(appInactive), name: NSApplication.didResignActiveNotification, object: nil)
        scan()
        let t = Timer(timeInterval: 0.01, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
        let u = Timer(timeInterval: 1.5, target: self, selector: #selector(watchUSB), userInfo: nil, repeats: true)
        RunLoop.main.add(u, forMode: .common)
        usbTimer = u
        watchUSB()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        // AppKit focuses the first text field; release it so the letter keys play notes.
        window.makeFirstResponder(nil)
    }

    // MARK: Layout

    private func add<V: NSView>(_ v: V, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> V {
        v.frame = NSRect(x: x, y: y, width: w, height: h)
        root.addSubview(v)
        return v
    }

    @discardableResult
    private func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat = 20,
                       size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .white) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.lineBreakMode = .byTruncatingTail
        return add(l, x, y, w, h)
    }

    @discardableResult
    private func button(_ title: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ handler: @escaping () -> Void) -> ActionButton {
        add(ActionButton(title, handler), x, y, w, 32)
    }

    private func build() {
        label("RUMBLE / PIANO", 24, 14, 330, 34, size: 26, weight: .bold)
        label("ゲームパッドを、小さな楽器に。", 340, 26, 400, color: .pianoDim)

        label("01  接続", 26, 68, 100, weight: .semibold)
        devices = add(Popup([]) { [weak self] _ in self?.stop(); self?.selectPad(force: true) }, 120, 64, 260, 28)
        button("接続を確認", 388, 62, 120) { [weak self] in self?.stop(); self?.scan(force: true) }
        status = label("", 520, 68, 356)

        label("02  演奏", 26, 108, 100, weight: .semibold)
        songs = add(Popup(Score.presets.map { $0.0 }) { [weak self] in self?.chooseSong($0) }, 120, 104, 200, 28)
        label("テンポ", 345, 108, 50)
        tempo = add(NumberField(100, 30...240), 395, 104, 80, 28)
        tempo.onChange = { [weak self] _ in self?.stop() }
        tempoUnit = label("BPM", 482, 108, 45)
        label("強さ", 560, 108, 40)
        power.target = self; power.action = #selector(powerChanged)
        _ = add(power, 600, 104, 220, 28)
        powerText = label("65%", 830, 108, 50)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        _ = add(scroll, 26, 142, 848, 84)
        editor.frame = NSRect(x: 0, y: 0, width: 848, height: 84)
        editor.minSize = NSSize(width: 0, height: 84)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: 8, height: 8)
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        editor.backgroundColor = .pianoPanel
        editor.textColor = .white
        editor.insertionPointColor = .white
        scroll.documentView = editor

        midiButton = button("MIDIを開く", 20, 234, 116) { [weak self] in self?.chooseMidi() }
        audioButton = button("音声を開く", 136, 234, 116) { [weak self] in self?.chooseAudio() }
        parts = add(Popup([]) { [weak self] _ in self?.stop(); self?.showMidiText() }, 260, 236, 320, 28)
        routeButton = button("パート別設定", 586, 234, 130) { [weak self] in self?.editRoutes() }
        info = label("", 726, 240, 150, color: .pianoDim)

        playButton = button("▶  演奏", 20, 270, 140) { [weak self] in self?.play() }
        button("■  停止 / Esc", 160, 270, 130) { [weak self] in self?.stop() }
        pauseButton = button("一時停止", 290, 270, 100) { [weak self] in self?.togglePause() }
        button("楽譜を読込", 404, 270, 110) { [weak self] in self?.openScore() }
        button("楽譜を保存", 514, 270, 110) { [weak self] in self?.saveScore() }
        now = label("", 640, 273, 236, 26, size: 18, weight: .bold)
        progress.style = .bar; progress.isIndeterminate = false; progress.minValue = 0; progress.maxValue = 100
        _ = add(progress, 26, 306, 848, 12)

        let settings = UserDefaults.standard
        sound = add(CheckBox("MIDIの音を鳴らす（全パート）", on: settings.object(forKey: "sound") as? Bool ?? true) { [weak self] in
            self?.stop(); UserDefaults.standard.set($0, forKey: "sound")
        }, 26, 328, 230, 22)
        label("振動の遅延 ms", 280, 329, 100)
        offset = add(NumberField(settings.integer(forKey: "offset"), -500...500, step: 10), 382, 325, 84, 28)
        offset.onChange = { [weak self] in self?.stop(); UserDefaults.standard.set($0, forKey: "offset") }
        label("＋で振動を遅く、−で早く。ずれて感じたら調整（値は保存されます）", 478, 330, 400, size: 11, color: .pianoDim)

        for i in 0..<8 {
            let k = add(PianoKey(Score.japanese[i], "\(Score.names[i]) · \(Array("ASDFGHJK")[i])"), 26 + CGFloat(i) * 107, 364, 99, 74)
            k.onPress = { [weak self] in self?.manual(i) }
            k.onRelease = { [weak self] in self?.stopManual() }
            keys.append(k)
        }

        label("03  振動の設定", 26, 458, 110, weight: .semibold)
        motor = add(Popup(MotorLevels.modeNames, selected: 2) { [weak self] _ in self?.stop() }, 140, 454, 190, 28)
        pulse = add(CheckBox("パルス変調（実験）", on: true) { [weak self] _ in self?.stop() }, 350, 457, 160, 22)
        octave = add(Popup(["原音域（実験）", "1オクターブ下", "2オクターブ下", "3オクターブ下", "4オクターブ下"], selected: 2) { [weak self] _ in self?.stop() }, 512, 454, 160, 28)
        label("ON比率 %", 700, 458, 72)
        duty = add(NumberField(50, 10...90), 774, 454, 70, 28)
        duty.onChange = { [weak self] _ in self?.stop() }

        label("連続振動の強さ（パルス変調OFFのとき、音ごと）", 26, 496, 420, size: 12, color: .pianoDim)
        tuneNote = add(Popup(Score.names) { [weak self] _ in self?.commit(); self?.loadTune() }, 26, 518, 80, 28)
        for (i, name) in ["左", "右", "左トリガー", "右トリガー"].enumerated() {
            let x: [CGFloat] = [122, 256, 390, 578], w: [CGFloat] = [22, 22, 74, 74]
            label(name, x[i], 522, w[i])
            let f = add(NumberField(0, 0...65535, step: 500), x[i] + w[i] + 4, 518, 96, 28)
            tune.append(f)
        }
        button("試聴（1秒）", 762, 516, 114) { [weak self] in
            guard let self = self else { return }
            self.manual(self.tuneNote.indexOfSelectedItem)
        }
        button("調整値を保存", 20, 554, 130) { [weak self] in self?.saveTune() }
        button("初期値に戻す", 150, 554, 130) { [weak self] in self?.calibration = Calibration(); self?.loadTune() }
        button("5Hzで確認（2秒）", 280, 554, 150) { [weak self] in self?.pulseCheck() }
        swap = add(CheckBox("左右トリガーを入れ替える", on: settings.bool(forKey: "swapTriggers")) { [weak self] in
            guard let self = self else { return }
            self.stop(); self.pad.swapTriggers = $0; UserDefaults.standard.set($0, forKey: "swapTriggers")
            // A tuning belongs to the physical motor.
            self.tunings = Dictionary(uniqueKeysWithValues: self.tunings.map { (5 - $0.key, $0.value) })
            self.saveTunings(); self.showTunings()
        }, 450, 559, 220, 22)
        pad.swapTriggers = swap.isOn

        if let data = settings.data(forKey: "triggerTuning"), let t = try? JSONDecoder().decode([Int: MotorTuning].self, from: data) { tunings = t }
        hum = add(CheckBox("トリガーを音程で鳴らす", on: settings.bool(forKey: "hum")) { [weak self] in self?.setHum($0) }, 26, 597, 180, 22)
        tuneButton = button("トリガーを調律…", 206, 592, 150) { [weak self] in self?.askTune() }
        tuneInfo = label("", 366, 599, 510, size: 11, color: .pianoDim)
        showTunings()

        stats = label("", 26, 628, 848, size: 11, color: .pianoDim)
        button("接続の診断", 762, 554, 114) { [weak self] in self?.showDiagnosis() }
        label("使えるモーターはパッドとmacOSの対応状況で決まります。実際の音程・応答速度はパッドに依存します。", 26, 646, 848, size: 11, color: .pianoDim)
        label("パルス変調は指定周期でON/OFFする実験機能です。鍵盤は1秒で自動停止。別のアプリに切り替えるか Esc を押すとすぐ止まります。", 26, 662, 848, size: 11, color: .pianoDim)
    }

    // MARK: Controllers

    @objc private func padsChanged() { DispatchQueue.main.async { [weak self] in self?.stop(); self?.scan() } }

    private func scan(force: Bool = false) {
        let current = padList.indices.contains(devices.indexOfSelectedItem) ? padList[devices.indexOfSelectedItem].id : nil
        let usb = UsbPadPort.availablePads().filter { usbSeen.contains($0.registryID) }
        usbShown = Set(usb.map { $0.registryID })
        padList = GCController.controllers().map { .system($0) } + usb.map { .usb($0) }
        let names = padList.enumerated().map { "パッド \($0 + 1): \($1.name)" }
        devices.setItems(names.isEmpty ? ["パッドなし"] : names, selected: padList.firstIndex { $0.id == current } ?? 0)
        selectPad(force: force)
    }

    /// Lists a USB pad only once it has stayed free for a moment, so macOS's own driver goes first.
    @objc private func watchUSB() {
        if case .none = playing {} else { return }
        let now = Set(UsbPadPort.availablePads().map { $0.registryID })
        let ready = now.intersection(usbSeen)
        usbSeen = now
        if ready != usbShown { scan() }
    }

    func showDiagnosis() {
        let text = pad.diagnosis() + (tuneLog.isEmpty ? "" : "調律の結果:\n" + tuneLog)
        let a = NSAlert()
        a.messageText = "接続の診断"
        a.informativeText = text
        a.addButton(withTitle: "コピー")
        a.addButton(withTitle: "閉じる")
        a.beginSheetModal(for: window) { code in
            guard code == .alertFirstButtonReturn else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    private func selectPad(force: Bool = false) {
        let i = devices.indexOfSelectedItem
        pad.select(padList.indices.contains(i) ? padList[i] : nil, force: force)
        status.stringValue = pad.summary
        if let midi = midi, !routesEdited { routes = MotorAssignment.defaults(midi, triggers: pad.hasTriggers) }
    }

    /// Checks that the pad can play what is about to start.
    private func ready(triggers: Bool, _ hint: String = "このパッドのトリガーは振動しません。モーターを変更してください") -> Bool {
        selectPad()
        guard pad.available else { return false }
        if triggers && !pad.hasTriggers { status.stringValue = hint; return false }
        return true
    }

    // MARK: Material

    private var tuneIndex: Int { max(0, tuneNote.indexOfSelectedItem) }
    private var strength: Int { Int(60000 * power.doubleValue / 100) }
    private var pulseSettings: PulseSettings { PulseSettings(enabled: pulse.isOn, divisor: 1 << octave.indexOfSelectedItem, duty: Double(duty.value) / 100) }

    private func setMode(text: Bool, audio isAudio: Bool = false) {
        editor.isEditable = text
        for c in [pulse, octave] as [NSControl] { c.isEnabled = !isAudio }
        duty.isEnabled = !isAudio; tempo.isEnabled = !isAudio
        parts.isEnabled = midi != nil; routeButton.isEnabled = midi != nil
        tempoUnit.stringValue = isAudio ? "—" : text ? "BPM" : "%"
    }

    private func chooseSong(_ i: Int) {
        textMode()
        editor.string = Score.presets[i].1
    }

    private func textMode() {
        stop()
        midi = nil; audio = nil; routes = []
        parts.setItems([], selected: -1)
        info.stringValue = "C4:2 = 2拍"
        setMode(text: true)
    }

    private func choose(_ types: [UTType], _ then: @escaping (URL) -> Void) {
        stop()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.beginSheetModal(for: window) { code in
            if code == .OK, let url = panel.url { DispatchQueue.main.async { then(url) } }
        }
    }

    func chooseMidi() {
        if loading { return }
        choose([.midi] + ["mid", "midi"].compactMap { UTType(filenameExtension: $0) }) { [weak self] in
            do { try self?.openMidi($0) } catch { self?.alert("MIDIを読み込めません", error) }
        }
    }

    func openMidi(_ url: URL) throws {
        let song = try MidiSong.load(url)
        stop()
        audio = nil; midi = song; midiName = url.lastPathComponent
        routesEdited = false
        routes = MotorAssignment.defaults(song, triggers: pad.hasTriggers)
        songs.selectItem(at: -1)
        tempo.show(100)
        pulse.isOn = false
        parts.setItems(song.parts.map { $0.name }, selected: 0)
        info.stringValue = String(format: "MIDI · %.1f秒", song.duration)
        setMode(text: false)
        showMidiText()
    }

    private func showMidiText() {
        editor.string = midiName + "\n"
            + (useRoutes ? "音声は全パートを再生。「パート別設定」で各パートの担当モーターを選べます。"
                         : "音声は全パートを再生。選んだパートの高い音に合わせて振動します。")
            + "\nテンポ欄は再生速度（100 = 元の速度）。MIDIのテンポ変更を反映します。"
    }

    func chooseAudio() {
        if loading { return }
        choose([.audio]) { [weak self] url in self?.openAudio(url) }
    }

    private func openAudio(_ url: URL) {
        stop()
        setLoading(true)
        status.stringValue = "音声の低音波形を準備しています…"
        Task { [weak self] in
            let result = await Task.detached { Result { try AudioLoader.load(url) } }.value
            guard let self = self else { return }
            self.setLoading(false)
            switch result {
            case .success(let signal): self.showAudio(signal, url.lastPathComponent)
            case .failure(let error): self.status.stringValue = "音声を読み込めません"; self.alert("音声を読み込めません", error)
            }
        }
    }

    private func setLoading(_ on: Bool) {
        loading = on
        for c in [playButton, midiButton, audioButton, songs] as [NSControl] { c.isEnabled = !on }
    }

    private func showAudio(_ signal: AudioSignal, _ name: String) {
        textMode()
        audio = signal
        songs.selectItem(at: -1)
        pulse.isOn = false
        editor.string = name + "\nパッドだけで再生：低音波形をモーターへ送ります。Macから音は出ません。\n原音・声・高音の再現はできません。モーターを選んで「演奏」。"
        parts.setItems(["音声波形 / 低域160 Hz / スピーカー出力なし"], selected: 0)
        info.stringValue = String(format: "音声 · %.1f秒", signal.duration)
        setMode(text: false, audio: true)
        status.stringValue = "音声を読み込みました"
    }

    private func editRoutes() {
        guard let midi = midi else { return }
        stop()
        selectPad()
        let sheet = RoutingSheet(song: midi, assignments: routes, enabled: useRoutes, triggers: pad.hasTriggers)
        sheet.present(on: window) { [weak self] on, result in
            guard let self = self else { return }
            self.useRoutes = on; self.routes = result; self.routesEdited = true
            self.showMidiText()
        }
    }

    private func openScore() {
        choose([.plainText]) { [weak self] url in
            guard let self = self else { return }
            do {
                let data = try Data(contentsOf: url)
                guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .shiftJIS) else { throw AppError("文字コードを判別できません。") }
                _ = try Score.parse(text)
                self.songs.selectItem(at: -1)
                self.textMode()
                self.editor.string = text
            } catch { self.alert("楽譜を読み込めません", error) }
        }
    }

    private func saveScore() {
        guard midi == nil && audio == nil else {
            alert("楽譜を保存できません", AppError("MIDIや音声の書き出しには未対応です。内蔵曲を選ぶとテキスト楽譜へ戻ります。"))
            return
        }
        stop()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "score.txt"
        let text = editor.string
        panel.beginSheetModal(for: window) { [weak self] code in
            guard code == .OK, let url = panel.url else { return }
            do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { self?.alert("楽譜を保存できません", error) }
        }
    }

    // MARK: Calibration

    private static var calibrationURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/RumblePiano/calibration.txt")
    }
    private func loadTune() {
        let note = tuneIndex
        for (i, field) in tune.enumerated() {
            field.show(calibration.rows[note][i])
            field.onChange = { [weak self] in self?.calibration.rows[note][i] = $0 }
        }
    }
    private func saveTune() {
        commit()
        do {
            try FileManager.default.createDirectory(at: Self.calibrationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try calibration.text.write(to: Self.calibrationURL, atomically: true, encoding: .utf8)
            status.stringValue = "調整値を保存しました"
        } catch { alert("調整値を保存できません", error) }
    }

    // MARK: Playback

    /// Buttons do not take focus on macOS, so finish any number being typed first.
    private func commit() { window.makeFirstResponder(nil) }

    private func begin(_ mode: Playing) {
        playing = mode
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled], reason: "演奏中")
        }
    }

    private func play() {
        if loading { return }
        commit()
        stop()
        if let audio = audio { playAudio(audio) } else if let midi = midi { playMidi(midi) } else { playScore() }
    }

    private func playAudio(_ signal: AudioSignal) {
        let mode = motor.indexOfSelectedItem
        guard ready(triggers: MotorLevels.usesTriggers(mode) && mode != 6) else { return }
        guard driver.startAudio(signal, mode: mode, strength: strength) else { status.stringValue = "振動を送信できません"; return }
        begin(.audio)
        playButton.title = "音声波形 再生中"
    }

    private func playMidi(_ song: MidiSong) {
        let mode = motor.indexOfSelectedItem
        let triggers = useRoutes ? routes.contains { $0.motor >= 2 } : MotorLevels.usesTriggers(mode) && mode != 6
        guard ready(triggers: triggers, useRoutes ? "パート別設定のトリガーを左右に変更してください" : "このパッドのトリガーは振動しません。モーターを変更してください") else { return }
        let speed = Double(tempo.value) / 100
        let vibration: MidiVibration
        if useRoutes {
            vibration = MotorMixer(song: song, assignments: routes, strength: strength, pulse: pulseSettings, speed: speed, output: pad,
                                   voice: voice(song, routes))
        } else if humming(mode) {
            let i = max(0, parts.indexOfSelectedItem)
            let chosen = i > 0 ? [song.parts[i]] : song.parts.dropFirst().filter { $0.channel != 9 }
            vibration = tunedMixer(song, chosen, mode, speed)
        } else {
            let slices = song.build(song.parts[max(0, parts.indexOfSelectedItem)])
            guard slices.contains(where: { $0.pitch >= 0 }) else { status.stringValue = "このパートに演奏する音がありません"; return }
            vibration = SinglePartVibration(slices: slices, mode: mode, strength: strength, pulse: pulseSettings, speed: speed, output: pad, driver: driver)
        }
        do {
            let p = MidiPlayback(song: song, output: sound.isOn ? try SystemSynth() : nil, vibration: vibration,
                                 speed: speed, offset: Double(offset.value) / 1000)
            playback = p; playingSong = song
            begin(.midi)
            p.start()
            playButton.title = "MIDI演奏中…"
            pauseButton.isEnabled = true
            status.stringValue = (sound.isOn ? "MIDI音声＋振動を同期再生" : "MIDI振動のみ") + voiceNote
        } catch { stop(); alert("MIDIを再生できません", error) }
    }

    private func playScore() {
        do { notes = try Score.parse(editor.string) } catch { alert("楽譜を確認してください", error); return }
        let mode = motor.indexOfSelectedItem
        guard ready(triggers: MotorLevels.usesTriggers(mode) && mode != 6) else { return }
        if humming(mode) {
            let song = Score.song(notes), speed = Double(tempo.value) / 60
            voiceNote = ""
            startTuned(song, speed: speed)
            begin(.midi)
            pauseButton.isEnabled = true
            playButton.title = "演奏中…"
            status.stringValue = "トリガーの音程で演奏中" + voiceNote
            return
        }
        begin(.score)
        playButton.title = "演奏中…"
        noteIndex = 0; noteStart = 0; resting = false
        scoreEpoch = monotonicNow()
        if output(notes[0].pitch, seconds: notes[0].beats * 60 / Double(tempo.value)) { highlight(notes[0].pitch) }
    }

    // MARK: Tuned triggers

    /// True when the triggers should hum the notes in the motor mode chosen in the main window.
    private func humming(_ mode: Int) -> Bool { hum.isOn && !tunings.isEmpty && MotorLevels.usesTriggers(mode) }

    private func voice(_ song: MidiSong, _ assigned: [MotorAssignment]) -> TunedVoice? {
        voiceNote = ""
        guard hum.isOn else { return nil }
        let used = tunings.filter { t in assigned.contains { $0.motor == t.key } }
        guard !used.isEmpty else { return nil }
        let keys = Set(assigned.filter { used[$0.motor] != nil }.map { $0.part.key })
        let notes = song.tones.filter { keys.contains($0.track * 16 + $0.channel) }.map { (pitch: $0.pitch, seconds: $0.end - $0.start) }
        let v = TunedVoice(motors: used, notes: notes)
        if v.coverage < 0.95 { voiceNote = " · 音域外 \(Int(((1 - v.coverage) * 100).rounded()))%" }
        return v
    }

    private func tunedMixer(_ song: MidiSong, _ chosen: [MidiPart], _ mode: Int, _ speed: Double) -> MotorMixer {
        let on = MotorLevels.route(mode, 1, 1, 1, 1)
        let assigned = chosen.flatMap { part in (0..<4).filter { on[$0] > 0 }.map { MotorAssignment(part: part, motor: $0) } }
        return MotorMixer(song: song, assignments: assigned, strength: strength, pulse: pulseSettings, speed: speed, output: pad, voice: voice(song, assigned))
    }

    /// Plays keyboard notes and text scores, which always use the scale's own transposition.
    private func startTuned(_ song: MidiSong, speed: Double) {
        let mode = motor.indexOfSelectedItem, on = MotorLevels.route(mode, 1, 1, 1, 1)
        let scale = [60, 62, 64, 65, 67, 69, 71, 72].map { (pitch: $0, seconds: 1.0) }
        let used = tunings.filter { on[$0.key] > 0 }, part = MidiPart(track: 0)
        let v = used.isEmpty ? nil : TunedVoice(motors: used, notes: scale)
        if let v = v, v.coverage < 0.95 { voiceNote = " · 音域外 \(Int(((1 - v.coverage) * 100).rounded()))%" }
        let mixer = MotorMixer(song: song, assignments: (0..<4).filter { on[$0] > 0 }.map { MotorAssignment(part: part, motor: $0) },
                               strength: strength, pulse: pulseSettings, speed: speed, output: pad, voice: v)
        let p = MidiPlayback(song: song, output: nil, vibration: mixer, speed: speed, offset: 0)
        playback = p; playingSong = song
        p.start()
    }

    private func setHum(_ on: Bool) {
        stop()
        UserDefaults.standard.set(on, forKey: "hum")
        if on && !MotorLevels.usesTriggers(motor.indexOfSelectedItem) { motor.selectItem(at: 3) }
        if on && tunings.isEmpty { askTune() }
    }

    private func saveTunings() {
        if let data = try? JSONEncoder().encode(tunings) { UserDefaults.standard.set(data, forKey: "triggerTuning") }
    }

    private func showTunings() {
        guard tuneInfo != nil else { return }
        tuneInfo.stringValue = tunings.isEmpty ? "未調律。マイクで回転音を測り、強さを音程に合わせます（約35秒）"
            : tunings.sorted { $0.key < $1.key }.map { key, t in
                String(format: "%@ %.0f〜%.0f Hz（%.0f Hzで最も響く）", key == 2 ? "左" : "右", t.minHz, t.maxHz, t.loudest?.hz ?? 0)
            }.joined(separator: " / ")
    }

    private func askTune() {
        commit(); stop(); selectPad()
        guard pad.hasTriggers else { status.stringValue = "トリガーが振動するパッドをつないでください"; return }
        let a = NSAlert()
        a.messageText = "トリガーを調律します"
        a.informativeText = "トリガーを強さを変えながら順に回し、その音をMacのマイクで測ります。約35秒かかります。\n\n・静かな場所で、スピーカーの音を止める\n・パッドをMacのすぐ横の机に置き、測定中は触らない\n\n録音は音の高さを調べるためだけに使い、保存も送信もしません。"
        a.addButton(withTitle: "調律を始める"); a.addButton(withTitle: "取消")
        a.beginSheetModal(for: window) { [weak self] code in
            if code == .alertFirstButtonReturn { DispatchQueue.main.async { self?.requestTuning() } }
        }
    }

    private func requestTuning() {
        // Asked before tuning starts, because the permission dialog deactivates the app and that stops playback.
        Task { [weak self] in
            do { try await TriggerTuner.allowMicrophone(); self?.runTuning() } catch { self?.alert("調律できませんでした", error) }
        }
    }

    private func runTuning() {
        stop()
        tuneTask = Task { [weak self] in
            do {
                guard let self = self, !Task.isCancelled else { return }
                self.begin(.tuning)
                self.tuneButton.isEnabled = false; self.playButton.isEnabled = false
                let result = try await TriggerTuner.run(drive: { motor, level in
                    Pad.shared.send([0, 0, motor == 2 ? level : 0, motor == 3 ? level : 0])
                }, progress: { [weak self] value, text in
                    DispatchQueue.main.async {
                        guard let self = self, case .tuning = self.playing else { return }
                        self.progress.doubleValue = value * 100; self.status.stringValue = text
                    }
                })
                self.tuneLog = result.log
                self.tuneTask = nil
                self.stop()
                if result.motors.isEmpty {
                    self.status.stringValue = "調律できませんでした"
                    self.alert("音程を読み取れませんでした", AppError("パッドをMacのマイクにもっと近づけて、静かな場所で試してください。「接続の診断」に測定値が出ます。"))
                    return
                }
                self.tunings = result.motors
                self.saveTunings(); self.showTunings()
                self.hum.isOn = true; self.setHum(true)
                self.status.stringValue = result.motors.count == 2 ? "調律できました。鍵盤か「演奏」で試せます" : "片方のトリガーだけ調律できました"
            } catch is CancellationError {
            } catch {
                guard let self = self else { return }
                self.tuneTask = nil
                self.stop()
                self.alert("調律できませんでした", error)
            }
        }
    }

    private func togglePause() {
        guard let playback = playback else { return }
        do {
            try playback.togglePause()
            pauseButton.title = playback.paused ? "再開" : "一時停止"
            playButton.title = playback.paused ? "一時停止中" : "演奏中…"
        } catch { stop(); status.stringValue = error.localizedDescription }
    }

    private func manual(_ p: Int) {
        if loading || p < 0 { return }
        commit()
        stop()
        let mode = motor.indexOfSelectedItem
        guard ready(triggers: MotorLevels.usesTriggers(mode) && mode != 6) else { return }
        begin(.manual(until: monotonicNow() + 1))
        if humming(mode) {
            startTuned(Score.song([ScoreNote(pitch: p, beats: 1.2)]), speed: 1)
            highlight(p)
            return
        }
        if output(p, seconds: 1) { highlight(p) }
    }

    private func stopManual() { if case .manual = playing { stop() } }

    private func pulseCheck() {
        commit()
        stop()
        let mode = motor.indexOfSelectedItem, v = strength
        guard ready(triggers: MotorLevels.usesTriggers(mode) && mode != 6) else { return }
        begin(.manual(until: monotonicNow() + 2))
        if driver.start(MotorLevels.route(mode, v, v, v, v), hz: 5, duty: 0.5, seconds: 2) { status.stringValue = "5Hz: 0.1秒ON / 0.1秒OFF" }
        else { stop(); status.stringValue = "振動を送信できません" }
    }

    /// Plays one keyboard pitch, or silence for -1.
    private func output(_ p: Int, seconds: Double) -> Bool {
        if p < 0 { driver.stop(); return true }
        let mode = motor.indexOfSelectedItem, ok: Bool
        if pulse.isOn {
            let v = strength, s = pulseSettings
            ok = driver.start(MotorLevels.route(mode, v, v, v, v), hz: Score.frequency(p, s.divisor), duty: s.duty, seconds: seconds)
        } else {
            let v = calibration.rows[p].map { Int(Double($0) * power.doubleValue / 100) }
            ok = pad.send(MotorLevels.route(mode, v[0], v[1], v[2], v[3]))
        }
        if !ok { stop(); status.stringValue = "接続を確認してください" }
        return ok
    }

    private func highlight(_ p: Int) {
        for (i, k) in keys.enumerated() { k.lit = i == p }
        now.stringValue = p < 0 ? "—" : Score.names[p] + (pulse.isOn ? String(format: " / %.1f Hz", Score.frequency(p, pulseSettings.divisor)) : "")
    }

    func stop() {
        tuneTask?.cancel(); tuneTask = nil
        tuneButton.isEnabled = true; if !loading { playButton.isEnabled = true }
        playback?.dispose()
        playback = nil; playingSong = nil
        playing = .none
        driver.stop()
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        highlight(-1)
        playButton.title = "▶  演奏"
        pauseButton.title = "一時停止"; pauseButton.isEnabled = false
        progress.doubleValue = 0
    }

    @objc private func appInactive() { stop() }

    @objc private func powerChanged() {
        powerText.stringValue = "\(Int(power.doubleValue.rounded()))%"
        if case .midi = playing { stop() }
    }

    @objc private func tick() {
        let text = driver.diagnostics
        if stats.stringValue != text { stats.stringValue = text }
        let error = driver.takeError()
        if !error.isEmpty { stop(); status.stringValue = error; return }
        switch playing {
        case .none, .tuning: break
        case .manual(let end): if monotonicNow() >= end { stop() }
        case .audio:
            guard let audio = audio, let t = driver.audioPosition else { stop(); return }
            now.stringValue = String(format: "%.1f / %.1f 秒", t, audio.duration)
            progress.doubleValue = 100 * t / audio.duration
        case .midi:
            guard let p = playback, let song = playingSong else { return }
            if p.complete {
                let message = p.error
                stop()
                status.stringValue = message.isEmpty ? "再生が終了しました" : message
                return
            }
            let t = p.position, pitch = p.pitch
            now.stringValue = String(format: "%.1f秒 / ", t) + (pitch < 0 ? "休符" : MidiSong.noteName(pitch))
            progress.doubleValue = 100 * t / song.duration
            if midi == nil { for (i, k) in keys.enumerated() { k.lit = i == Score.key(pitch) } }
        case .score: scoreTick()
        }
    }

    private func scoreTick() {
        let perBeat = 60 / Double(tempo.value), beat = (monotonicNow() - scoreEpoch) / perBeat
        while beat >= noteStart + notes[noteIndex].beats {
            noteStart += notes[noteIndex].beats
            noteIndex += 1
            if noteIndex >= notes.count { stop(); return }
            let n = notes[noteIndex]
            resting = false
            guard output(n.pitch, seconds: n.beats * perBeat) else { return }
            highlight(n.pitch)
        }
        // A short gap separates repeated notes.
        if !resting && beat - noteStart > notes[noteIndex].beats * 0.88 { driver.stop(); resting = true }
        progress.doubleValue = 100 * Double(noteIndex + 1) / Double(notes.count)
    }

    // MARK: Keyboard and window

    private static let keyCodes: [UInt16: Int] = [0: 0, 1: 1, 2: 2, 3: 3, 5: 4, 4: 5, 38: 6, 40: 7] // A S D F G H J K

    private func key(_ event: NSEvent) -> Bool {
        if window.attachedSheet != nil { return false }
        if event.keyCode == 53 { if event.type == .keyDown { stop() }; return true }
        guard let p = Self.keyCodes[event.keyCode],
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        if let text = window.firstResponder as? NSTextView, text.isEditable { return false }
        if event.type == .keyUp { stopManual() } else if !event.isARepeat { manual(p) }
        return true
    }

    private func alert(_ title: String, _ error: Error) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = error.localizedDescription
        a.beginSheetModal(for: window, completionHandler: nil)
    }

    func shutdown() { stop(); timer?.invalidate(); usbTimer?.invalidate(); pad.close() }

    /// Draws the window to a PNG. Used by --smoke.
    func snapshot(to url: URL) throws {
        try need(!(window.firstResponder is NSText), "起動時に入力欄が選択されています")
        for f in tune { f.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification)) }
        try need(tune.map { $0.value } == calibration.rows[tuneIndex], "数値欄の読み取り")
        try Self.draw(root, to: url)
        if let midi = midi, let view = RoutingSheet(song: midi, assignments: routes, enabled: true, triggers: true).window?.contentView {
            try Self.draw(view, to: url.deletingPathExtension().appendingPathExtension("routing.png"))
        }
    }

    private static func draw(_ root: NSView, to url: URL) throws {
        root.layoutSubtreeIfNeeded()
        guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { throw AppError("snapshot") }
        root.cacheDisplay(in: root.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw AppError("png") }
        try png.write(to: url)
    }
}
