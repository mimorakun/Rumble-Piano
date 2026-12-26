import Foundation

/// Raw packets to and from a USB pad. Both calls block.
protocol GipTransport: AnyObject {
    func write(_ data: Data) throws
    func read() throws -> Data
    /// Makes blocked calls return with an error.
    func abort()
}

/// GIP, the protocol of wired Xbox One / Series pads. macOS only drives Microsoft's own.
enum GipPacket {
    static let system: UInt8 = 0x20, wantsAck: UInt8 = 0x10, fragment: UInt8 = 0x80
    static let hello: UInt8 = 0x02

    /// Sent before the pad does anything. Sequence numbers are filled in later.
    static let start: [[UInt8]] = [
        [0x05, system, 0, 1, 0x00],             // power on
        [0x0A, system, 0, 3, 0x00, 0x01, 0x14], // light on
        [0x06, system, 0, 2, 0x01, 0x00],       // skip authentication
    ]
    static let holdSeconds = 2.55

    /// Levels are 0...65535; the pad takes 0...100. The pad stops by itself after holdSeconds.
    static func rumble(_ v: Levels) -> [UInt8] {
        func percent(_ x: Int) -> UInt8 { x <= 0 ? 0 : UInt8(max(1, min(100, x * 100 / 65535))) }
        return [0x09, 0, 0, 9, 0, 0x0F, percent(v[2]), percent(v[3]), percent(v[0]), percent(v[1]), 0xFF, 0, 0]
    }

    /// The acknowledgement for a received packet, or nil when none is wanted.
    static func ack(_ p: [UInt8]) -> [UInt8]? {
        guard p.count >= 4, p[1] & wantsAck != 0, p[1] & fragment == 0, p[3] < 128 else { return nil }
        return [0x01, system | p[1] & 7, p[2], 9, 0, p[0], p[1] & system, p[3], 0, 0, 0, 0, 0]
    }
}

/// Runs one pad: a reader that answers it, and a writer that always sends the newest levels.
final class GipSession: @unchecked Sendable {
    private let transport: GipTransport
    private let condition = NSCondition()
    private let writerDone = DispatchSemaphore(value: 0), readerDone = DispatchSemaphore(value: 0)
    private var controls: [[UInt8]] = GipPacket.start
    private var wanted = silentLevels, sent: Levels?, sentAt = 0.0
    private var closing = false, failure: String?
    private var sequence: UInt8 = 0, received = 0, written = 0, hellos = 0

    init(transport: GipTransport) {
        self.transport = transport
        startTimingThread("Pad output") { [self] in writeLoop(); writerDone.signal() }
        let reader = Thread { [self] in readLoop(); readerDone.signal() }
        reader.name = "Pad input"
        reader.start()
    }

    private func locked<T>(_ body: () -> T) -> T { condition.lock(); defer { condition.unlock() }; return body() }

    var healthy: Bool { locked { failure == nil && !closing } }
    var report: String { locked { "受信 \(received) / 送信 \(written) / 起動通知 \(hellos)" + (failure.map { " / エラー: \($0)" } ?? "") } }

    /// Returns false when the pad is gone. Values that change faster than USB allows are skipped, never queued.
    func set(_ levels: Levels) -> Bool {
        locked {
            guard failure == nil, !closing else { return false }
            if wanted != levels { wanted = levels; condition.signal() }
            return true
        }
    }

    func close() {
        let first: Bool = locked { defer { closing = true; wanted = silentLevels; condition.broadcast() }; return !closing }
        guard first else { return }
        _ = writerDone.wait(timeout: .now() + 0.3)
        transport.abort()
        _ = readerDone.wait(timeout: .now() + 0.3)
    }

    private func fail(_ error: Error) {
        locked { if failure == nil && !closing { failure = error.localizedDescription }; condition.broadcast() }
    }

    private func writeLoop() {
        while true {
            condition.lock()
            var packet: [UInt8]?
            while packet == nil {
                if failure != nil { condition.unlock(); return }
                if !controls.isEmpty { packet = controls.removeFirst(); break }
                let holding = wanted != silentLevels
                let renewAt = sentAt + GipPacket.holdSeconds - 0.5
                if wanted != sent || (holding && monotonicNow() >= renewAt) {
                    sent = wanted; sentAt = monotonicNow()
                    packet = GipPacket.rumble(wanted)
                } else if closing {
                    condition.unlock(); return
                } else if holding {
                    _ = condition.wait(until: Date(timeIntervalSinceNow: max(0.001, renewAt - monotonicNow())))
                } else { condition.wait() }
            }
            var p = packet!
            // Acknowledgements repeat the pad's own number; everything else counts 1...255.
            if p[0] != 0x01 { sequence = sequence == 255 ? 1 : sequence + 1; p[2] = sequence }
            condition.unlock()
            do { try transport.write(Data(p)); locked { written += 1 } } catch { fail(error); return }
        }
    }

    private func readLoop() {
        while true {
            do {
                let p = [UInt8](try transport.read())
                locked {
                    received += 1
                    if let ack = GipPacket.ack(p) { controls.append(ack) }
                    if p.first == GipPacket.hello {
                        // The pad has just powered up, so start it again and resend the levels.
                        hellos += 1
                        controls.append(contentsOf: GipPacket.start)
                        sent = nil
                    }
                    condition.signal()
                }
                if locked({ closing || failure != nil }) { return }
            } catch { fail(error); return }
        }
    }
}
