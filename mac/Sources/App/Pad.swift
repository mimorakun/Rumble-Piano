import CoreHaptics
import Foundation
import GameController

/// One vibration motor, driven by an endless haptic event whose intensity is updated live.
private final class HapticMotor: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var engine: CHHapticEngine?
    private var player: CHHapticPatternPlayer?
    private var active = false
    private var level = 0

    init?(_ haptics: GCDeviceHaptics, _ locality: GCHapticsLocality) {
        guard let engine = haptics.createEngine(withLocality: locality) else { return nil }
        self.engine = engine
        engine.stoppedHandler = { [weak self] _ in self?.lost(restart: false) }
        engine.resetHandler = { [weak self] in self?.lost(restart: true) }
        do { try engine.start() } catch { return nil }
    }

    var healthy: Bool { lock.lock(); defer { lock.unlock() }; return engine != nil }

    private func lost(restart: Bool) {
        lock.lock(); defer { lock.unlock() }
        player = nil; active = false; level = 0
        if !restart { engine = nil } else { do { try engine?.start() } catch { engine = nil } }
    }

    func set(_ value: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let engine = engine else { return false }
        if value == level && (active || value == 0) { return true }
        if value == 0 && !active { level = 0; return true }
        do {
            let player = try self.player ?? makePlayer(engine)
            self.player = player
            let intensity = CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: Float(value) / 65535, relativeTime: 0)
            try player.sendParameters([intensity], atTime: CHHapticTimeImmediate)
            if !active { try player.start(atTime: CHHapticTimeImmediate); active = true }
            level = value
            return true
        } catch { return false }
    }

    private func makePlayer(_ engine: CHHapticEngine) throws -> CHHapticPatternPlayer {
        let full = CHHapticEventParameter(parameterID: .hapticIntensity, value: 1)
        let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [full], relativeTime: 0,
                                  duration: TimeInterval(GCHapticDurationInfinite))
        return try engine.makePlayer(with: CHHapticPattern(events: [event], parameters: []))
    }

    /// Ends the haptic event itself rather than just turning the level down.
    func silence() {
        lock.lock(); defer { lock.unlock() }
        if active { try? player?.stop(atTime: CHHapticTimeImmediate) }
        active = false; level = 0
    }

    func close() {
        silence()
        lock.lock(); defer { lock.unlock() }
        player = nil
        engine?.stop(completionHandler: nil)
        engine = nil
    }
}

private final class UsbTransport: GipTransport {
    private let port: UsbPadPort
    init(_ id: UInt64) throws { port = try UsbPadPort(registryID: id) }
    func write(_ data: Data) throws { try port.writePacket(data) }
    func read() throws -> Data { try port.readPacket() }
    func abort() { port.cancel() }
}

/// A pad the user can choose: one that macOS supports, or a USB pad this app drives itself.
enum PadChoice {
    case system(GCController)
    case usb(UsbPadInfo)

    var name: String {
        switch self {
        case .system(let c): return c.vendorName ?? c.productCategory
        case .usb(let p): return p.name + "（USB）"
        }
    }
    var id: String {
        switch self {
        case .system(let c): return "\(ObjectIdentifier(c))"
        case .usb(let p): return "usb-\(p.registryID)"
        }
    }
}

/// The selected controller's motors.
final class Pad: MotorOutput, @unchecked Sendable {
    static let shared = Pad()
    private let lock = NSRecursiveLock()
    private var choice: PadChoice?
    private var usb: GipSession?
    private var usbError = ""
    private var motors: [HapticMotor?] = [nil, nil, nil, nil]
    /// Used when the controller exposes only one combined body motor.
    private var combined: HapticMotor?
    private var _swapTriggers = false

    var swapTriggers: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _swapTriggers }
        set { silence(); lock.lock(); _swapTriggers = newValue; lock.unlock() }
    }
    var hasBody: Bool { lock.lock(); defer { lock.unlock() }; return usb != nil || combined != nil || motors[0] != nil || motors[1] != nil }
    var hasTriggers: Bool { lock.lock(); defer { lock.unlock() }; return usb != nil || (motors[2] != nil && motors[3] != nil) }
    var available: Bool { hasBody || hasTriggers }

    /// Connects to a controller. Keeps working engines unless `force` is set.
    func select(_ next: PadChoice?, force: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        let all = motors.compactMap { $0 } + [combined].compactMap { $0 }
        let working = usb?.healthy ?? (!all.isEmpty && all.allSatisfy { $0.healthy })
        if !force, next?.id == choice?.id, working { return }
        usb?.close(); usb = nil; usbError = ""
        all.forEach { $0.close() }
        motors = [nil, nil, nil, nil]; combined = nil; choice = next
        if case .usb(let info)? = next {
            do { usb = GipSession(transport: try UsbTransport(info.registryID)) } catch { usbError = error.localizedDescription }
            return
        }
        guard case .system(let controller)? = next, let haptics = controller.haptics else { return }
        let supported = haptics.supportedLocalities
        let localities: [GCHapticsLocality] = [.leftHandle, .rightHandle, .leftTrigger, .rightTrigger]
        for (i, locality) in localities.enumerated() where supported.contains(locality) {
            motors[i] = HapticMotor(haptics, locality)
        }
        if motors[0] == nil && motors[1] == nil {
            combined = HapticMotor(haptics, supported.contains(.handles) ? .handles : .default)
        }
    }

    var summary: String {
        lock.lock(); defer { lock.unlock() }
        guard choice != nil else { return "○ 未接続 · パッドをつないでください" }
        if !usbError.isEmpty { return "△ " + usbError }
        if let usb = usb { return usb.healthy ? "● 接続済み（USB直結・左右＋トリガー）" : "○ USBの接続が切れました" }
        guard available else { return "△ このパッドの振動はmacOSから使えません" }
        return "● 接続済み（" + (combined != nil ? "本体は1系統" : "左右") + (hasTriggers ? "＋トリガー" : "・トリガー振動なし") + "）"
    }

    func send(_ levels: Levels) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard available else { return false }
        var v = levels.map { max(0, min(65535, $0)) }
        if _swapTriggers { v.swapAt(2, 3) }
        if let usb = usb { return usb.set(v) }
        var ok = true
        if let combined = combined { ok = combined.set(max(v[0], v[1])) }
        for (motor, value) in zip(motors, v) { if let motor = motor, !motor.set(value) { ok = false } }
        return ok
    }

    func silence() {
        lock.lock(); defer { lock.unlock() }
        _ = usb?.set(silentLevels)
        motors.forEach { $0?.silence() }
        combined?.silence()
    }

    func close() { select(nil, force: true) }

    /// Text for troubleshooting a pad that is not recognized.
    func diagnosis() -> String {
        lock.lock(); defer { lock.unlock() }
        let version = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        var s = "Rumble Piano \(version) / macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n状態: \(summary)\n"
        if let usb = usb { s += "USB通信: \(usb.report)\n" }
        s += "macOSが認識したパッド:\n"
        let known = GCController.controllers()
        if known.isEmpty { s += "- なし\n" }
        for c in known {
            let parts = c.haptics?.supportedLocalities.map { $0.rawValue }.sorted().joined(separator: ", ")
            s += "- \(c.vendorName ?? "?") / \(c.productCategory) / 振動: \(parts ?? "なし")\n"
        }
        return s + "USB機器:\n" + UsbPadPort.report()
    }
}
