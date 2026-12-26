import Foundation

struct ScoreNote { var pitch: Int; var beats: Double }

enum Score {
    static let names = ["C4", "D4", "E4", "F4", "G4", "A4", "B4", "C5"]
    static let japanese = ["ド", "レ", "ミ", "ファ", "ソ", "ラ", "シ", "ド↑"]
    static let presets = [
        ("きらきら星", "C4 C4 G4 G4 A4 A4 G4:2 F4 F4 E4 E4 D4 D4 C4:2"),
        ("歓喜の歌", "E4 E4 F4 G4 G4 F4 E4 D4 C4 C4 D4 E4 E4:1.5 D4:0.5 D4:2"),
        ("音階", "C4 D4 E4 F4 G4 A4 B4 C5 C5 B4 A4 G4 F4 E4 D4 C4"),
    ]

    static func frequency(_ pitch: Int, _ divisor: Int) -> Double {
        let offsets = [0, 2, 4, 5, 7, 9, 11, 12]
        return 261.625565 * pow(2, Double(offsets[pitch]) / 12) / Double(divisor)
    }

    static func parse(_ input: String) throws -> [ScoreNote] {
        var result: [ScoreNote] = []
        // \r\n is a single Character in Swift, so split on whitespace as a class.
        for raw in input.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "|" }) {
            let part = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            var beats = 1.0
            if part.count > 1 {
                guard part.count == 2, let v = Double(part[1]), v.isFinite, v >= 0.125, v <= 16
                else { throw AppError("長さは 0.125〜16 拍で指定してください: \(raw)") }
                beats = v
            }
            let pitch: Int
            if part[0].uppercased() == "R" || part[0] == "休" { pitch = -1 }
            else if let p = names.firstIndex(of: part[0].uppercased()) ?? japanese.firstIndex(of: part[0]) { pitch = p }
            else { throw AppError("使える音: C4 D4 E4 F4 G4 A4 B4 C5 R（ドレミ表記も可）: \(raw)") }
            result.append(ScoreNote(pitch: pitch, beats: beats))
            try need(result.count <= 2048, "2048音以内にしてください。")
        }
        try need(!result.isEmpty, "音符を入力してください。")
        return result
    }
}

extension Score {
    /// The same melody as a song, for playing through the MIDI engine. One beat is one second.
    static func song(_ notes: [ScoreNote]) -> MidiSong {
        let offsets = [0, 2, 4, 5, 7, 9, 11, 12]
        var song = MidiSong()
        for n in notes {
            if n.pitch >= 0 {
                song.tones.append(MidiTone(start: song.duration, end: song.duration + n.beats * 0.88, pitch: 60 + offsets[n.pitch], velocity: 127))
            }
            song.duration += n.beats
        }
        return song
    }
    /// Keyboard index for a MIDI pitch, or -1.
    static func key(_ pitch: Int) -> Int { [0, 2, 4, 5, 7, 9, 11, 12].firstIndex(of: pitch - 60) ?? -1 }
}

/// Per-note levels for continuous vibration. Same file format as the Windows version.
struct Calibration: Equatable {
    /// rows[note][motor]
    var rows: [Levels] = Calibration.defaults
    static let defaults: [Levels] = {
        let l = [9000, 14000, 20000, 25000, 32000, 39000, 47000, 55000]
        let r = [11000, 16000, 22000, 28000, 35000, 42000, 51000, 60000]
        let t = [8000, 14000, 21000, 28000, 36000, 44000, 53000, 63000]
        return (0..<8).map { [l[$0], r[$0], t[$0], t[$0]] }
    }()

    var text: String { rows.map { $0.map(String.init).joined(separator: ",") }.joined(separator: "\n") + "\n" }

    init() {}
    init?(text: String) {
        let lines = text.split(whereSeparator: { $0.isNewline })
        guard lines.count == 8 else { return nil }
        for (i, line) in lines.enumerated() {
            let v = line.split(separator: ",").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? -1 }
            guard v.count == 2 || v.count == 4, v.allSatisfy({ (0...65535).contains($0) }) else { return nil }
            rows[i].replaceSubrange(0..<v.count, with: v)
        }
    }
}
