package io.github.mimorakun.rumblepiano.core;

import java.util.Arrays;
import java.util.List;
import java.util.Locale;

/** Text scores such as "C4 D4:2 R ミ:0.5", in the same format as the Windows version. */
public final class Score {
    private Score() { }
    public static final String[] TITLES = {"きらきら星", "歓喜の歌", "音階"};
    public static final String[] PRESETS = {
            "C4 C4 G4 G4 A4 A4 G4:2 F4 F4 E4 E4 D4 D4 C4:2",
            "E4 E4 F4 G4 G4 F4 E4 D4 C4 C4 D4 E4 E4:1.5 D4:0.5 D4:2",
            "C4 D4 E4 F4 G4 A4 B4 C5 C5 B4 A4 G4 F4 E4 D4 C4"};
    private static final List<String> NAMES = Arrays.asList("C4", "D4", "E4", "F4", "G4", "A4", "B4", "C5");
    private static final List<String> JAPANESE = Arrays.asList("ド", "レ", "ミ", "ファ", "ソ", "ラ", "シ", "ド↑");
    private static final int[] OFFSETS = {0, 2, 4, 5, 7, 9, 11, 12};

    /** One beat is one second; the tempo is applied as playback speed. */
    public static MidiSong parse(String text) throws MidiSong.FormatException {
        MidiSong song = new MidiSong();
        int count = 0;
        for (String raw : text.split("[\\s,|\u3000]+")) {
            if (raw.isEmpty()) continue;
            MidiSong.need(++count <= 2048, "2048音以内にしてください。");
            String[] part = raw.split(":", -1);
            double beats = 1;
            if (part.length > 1) {
                try { beats = part.length == 2 ? Double.parseDouble(part[1]) : Double.NaN; }
                catch (NumberFormatException e) { beats = Double.NaN; }
                MidiSong.need(beats >= 0.125 && beats <= 16, "長さは 0.125〜16 拍で指定してください: " + raw);
            }
            String name = part[0].toUpperCase(Locale.ROOT);
            if (!name.equals("R") && !name.equals("休")) {
                int i = NAMES.indexOf(name);
                if (i < 0) i = JAPANESE.indexOf(part[0]);
                MidiSong.need(i >= 0, "使える音: C4 D4 E4 F4 G4 A4 B4 C5 R（ドレミ表記も可）: " + raw);
                int pitch = 60 + OFFSETS[i];
                double end = song.duration + beats * 0.88; // a short gap separates repeated notes
                song.tones.add(new MidiSong.Tone(0, 0, song.duration, end, pitch, 100));
                song.messages.add(new MidiSong.Message(song.duration, 144, pitch, 100));
                song.messages.add(new MidiSong.Message(end, 128, pitch, 0));
            }
            song.duration += beats;
        }
        MidiSong.need(!song.tones.isEmpty(), "音符を入力してください。");
        return song;
    }

    /** With a constant vibration, keyboard pitch is expressed as strength (from the Windows defaults). */
    public static double strengthFor(int pitch) {
        return Math.max(0.15, Math.min(1, (11000 + (60000 - 11000) * (pitch - 60) / 12.0) / 60000));
    }
}
