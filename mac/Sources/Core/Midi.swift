import Foundation

final class MidiTone {
    let start, end: Double
    let pitch, velocity, track, channel: Int
    init(track: Int = 0, channel: Int = 0, start: Double, end: Double, pitch: Int, velocity: Int) {
        self.track = track; self.channel = channel; self.start = start; self.end = end
        self.pitch = pitch; self.velocity = velocity
    }
}

/// The highest sounding note over an interval. pitch -1 is a rest.
struct MidiSlice {
    var start, end: Double; var pitch, velocity: Int
    /// False when the same note simply continues from the previous slice.
    var onset = true
}
/// track -1 means every part except drums.
struct MidiPart { var name = ""; var track: Int; var channel = 0; var key: Int { track * 16 + channel } }

struct MidiMessage {
    var time: Double
    var status, data1, data2: UInt8
    var kind: UInt8 { status & 0xF0 }
    var channel: Int { Int(status & 15) }
}

struct MidiSong {
    var messages: [MidiMessage] = []
    var tones: [MidiTone] = []
    var parts: [MidiPart] = []
    var duration = 0.0

    private struct Event { var tick, order, track: Int; var tempo = 0; var status: UInt8 = 0, a: UInt8 = 0, v: UInt8 = 0 }

    private struct Reader {
        let b: [UInt8]; var p = 0; var end: Int
        mutating func byte() throws -> Int {
            try need(p < end, "MIDIデータが途中で切れています。")
            defer { p += 1 }
            return Int(b[p])
        }
        mutating func number(_ n: Int) throws -> Int {
            var v = 0
            for _ in 0..<n { v = v * 256 + (try byte()) }
            return v
        }
        mutating func variable() throws -> Int {
            var v = 0
            for _ in 0..<4 { let x = try byte(); v = v << 7 | x & 127; if x < 128 { return v } }
            throw AppError("MIDIの可変長数値が不正です。")
        }
        func tag(_ s: String) -> Bool { p + 4 <= b.count && Array(b[p..<p + 4]) == Array(s.utf8) }
    }

    static func load(_ url: URL) throws -> MidiSong {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        try need(size <= 16 * 1024 * 1024, "MIDIは16MB以内にしてください。")
        return try parse([UInt8](Data(contentsOf: url)))
    }

    static func parse(_ b: [UInt8]) throws -> MidiSong {
        var r = Reader(b: b, end: b.count)
        try need(b.count >= 14 && r.tag("MThd"), "標準MIDIファイル（.mid / .midi）を選んでください。")
        r.p = 4
        let len = try r.number(4)
        try need(len >= 6 && len <= b.count - 8, "MIDIヘッダーが不正です。")
        let format = try r.number(2), tracks = try r.number(2), division = try r.number(2)
        try need(format == 0 || format == 1, "MIDI形式0 / 1に対応しています。形式2は未対応です。")
        try need(tracks > 0 && tracks <= 256 && (format != 0 || tracks == 1), "トラック数が不正です（上限256）。")
        try need(division & 32768 == 0 && division > 0, "SMPTE時間形式は未対応です。PPQN形式で保存してください。")
        r.p = 8 + len

        var events: [Event] = [], names = [String](repeating: "", count: tracks)
        var order = 0, lastTick = 0
        for tr in 0..<tracks {
            r.end = b.count
            try need(r.p <= b.count - 8 && r.tag("MTrk"), "MIDIトラックが見つかりません。")
            r.p += 4
            let size = try r.number(4)
            try need(size <= b.count - r.p, "MIDIトラックの長さが不正です。")
            r.end = r.p + size
            var running = 0, tick = 0, ended = false
            while r.p < r.end {
                order += 1
                try need(order <= 500_000, "MIDIイベントが多すぎます（上限50万）。")
                tick += try r.variable()
                var s = try r.byte()
                if s < 128 { try need(running != 0, "ランニングステータスが不正です。"); r.p -= 1; s = running }
                if s == 255 {
                    let type = try r.byte(), n = try r.variable()
                    try need(n <= r.end - r.p, "MIDIメタイベントが不正です。")
                    let next = r.p + n
                    if type == 81 {
                        try need(n == 3, "テンポ情報が不正です。")
                        let t = try r.number(3)
                        try need(t > 0, "テンポは0にできません。")
                        events.append(Event(tick: tick, order: order, track: tr, tempo: t))
                    }
                    if type == 3 { names[tr] = decodeName(Data(b[next - n..<next])) }
                    r.p = next
                    if type == 47 { try need(n == 0, "トラック終端が不正です。"); ended = true; break }
                    continue
                }
                if s == 240 || s == 247 {
                    running = 0
                    let n = try r.variable()
                    try need(n <= r.end - r.p, "SysExイベントが不正です。")
                    r.p += n
                    continue
                }
                try need(s >= 128 && s < 240, "対応しないMIDIイベントです。")
                running = s
                let kind = s & 240, a = try r.byte()
                let v = kind == 192 || kind == 208 ? 0 : try r.byte()
                try need(a < 128 && v < 128, "MIDIデータ値が不正です。")
                events.append(Event(tick: tick, order: order, track: tr, status: UInt8(s), a: UInt8(a), v: UInt8(v)))
            }
            try need(ended, "MIDIのトラック終端がありません。")
            lastTick = max(lastTick, tick)
            r.p = r.end
        }

        events.sort { ($0.tick, $0.order) < ($1.tick, $1.order) }
        var song = MidiSong(), seconds = 0.0, previous = 0, tempo = 500_000
        func span(_ ticks: Int) -> Double { Double(ticks) * Double(tempo) / Double(division) / 1_000_000 }
        struct Pending { var time: Double; var velocity: Int }
        var pending: [Int: [Pending]] = [:]
        for e in events {
            seconds += span(e.tick - previous)
            previous = e.tick
            if e.tempo > 0 { tempo = e.tempo; continue }
            let m = MidiMessage(time: seconds, status: e.status, data1: e.a, data2: e.v)
            song.messages.append(m)
            guard m.kind == 128 || m.kind == 144 else { continue }
            let key = (e.track * 16 + m.channel) * 128 + Int(e.a)
            if m.kind == 144 && e.v > 0 {
                pending[key, default: []].append(Pending(time: seconds, velocity: Int(e.v)))
            } else if let on = pending[key]?.first {
                pending[key]!.removeFirst()
                if seconds > on.time {
                    song.tones.append(MidiTone(track: e.track, channel: m.channel, start: on.time, end: seconds,
                                               pitch: Int(e.a), velocity: on.velocity))
                }
            }
        }
        song.duration = seconds + span(lastTick - previous)
        try need(song.duration <= 7200, "2時間を超えるMIDIは未対応です。")
        for (key, queue) in pending {
            for on in queue where song.duration > on.time {
                song.tones.append(MidiTone(track: key / 2048, channel: key / 128 % 16, start: on.time,
                                           end: song.duration, pitch: key % 128, velocity: on.velocity))
            }
        }
        song.tones.sort { ($0.start, $0.track, $0.channel, $0.pitch) < ($1.start, $1.track, $1.channel, $1.pitch) }
        try need(!song.tones.isEmpty, "演奏できるノートがありません。")
        song.parts = [MidiPart(name: "全パート（ドラム除外 / 高音優先）", track: -1)]
        var seen = Set<Int>()
        for n in song.tones {
            var part = MidiPart(track: n.track, channel: n.channel)
            guard seen.insert(part.key).inserted else { continue }
            part.name = "Tr \(n.track + 1) / Ch \(n.channel + 1) \(names[n.track])" + (n.channel == 9 ? " [ドラム]" : "")
            song.parts.append(part)
        }
        return song
    }

    private static func decodeName(_ data: Data) -> String {
        // Japanese MIDI files often carry Shift_JIS names.
        let s = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .shiftJIS)
            ?? String(decoding: data, as: UTF8.self)
        return s.replacingOccurrences(of: "\0", with: " ")
    }

    func build(_ part: MidiPart, includeDrums: Bool = false) -> [MidiSlice] {
        let chosen = tones.filter {
            part.track < 0 ? (includeDrums || $0.channel != 9) : $0.track == part.track && $0.channel == part.channel
        }
        return MidiSong.slices(chosen, duration: duration)
    }

    static func slices(_ tones: [MidiTone], duration: Double) -> [MidiSlice] {
        struct Edge { var time: Double; var tone: Int; var on: Bool }
        var edges: [Edge] = []
        for (i, n) in tones.enumerated() {
            edges.append(Edge(time: n.start, tone: i, on: true))
            edges.append(Edge(time: n.end, tone: i, on: false))
        }
        edges.sort { ($0.time, $0.tone) < ($1.time, $1.tone) }
        var result: [MidiSlice] = [], active = [[Int]](repeating: [], count: 128)
        var previous = 0.0, pos = 0, sounding = -1
        while pos < edges.count {
            let t = edges[pos].time
            if t > previous {
                let pitch = active.lastIndex { !$0.isEmpty } ?? -1
                let velocity = pitch < 0 ? 0 : tones[active[pitch].last!].velocity
                let tone = pitch < 0 ? -1 : active[pitch].last!
                result.append(MidiSlice(start: previous, end: t, pitch: pitch, velocity: velocity, onset: tone != sounding))
                sounding = tone
            }
            while pos < edges.count && edges[pos].time == t {
                let e = edges[pos], p = tones[e.tone].pitch
                if e.on { active[p].append(e.tone) } else { active[p].removeAll { $0 == e.tone } }
                pos += 1
            }
            previous = t
        }
        if previous < duration { result.append(MidiSlice(start: previous, end: duration, pitch: -1, velocity: 0)) }
        return result
    }

    /// Program number (0-127) in effect at the part's first note.
    func initialProgram(_ part: MidiPart) -> Int {
        let first = tones.first { $0.track == part.track && $0.channel == part.channel }?.start ?? .infinity
        return Int(messages.last { $0.time <= first && $0.status == 192 | UInt8(part.channel) }?.data1 ?? 0)
    }

    static func frequency(_ note: Int, _ divisor: Int) -> Double { 440 * pow(2, Double(note - 69) / 12) / Double(divisor) }
    static func noteName(_ note: Int) -> String {
        ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"][note % 12] + "\(note / 12 - 1)"
    }
}
