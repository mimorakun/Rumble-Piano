package io.github.mimorakun.rumblepiano.core;

import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collection;
import java.util.Comparator;
import java.util.HashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Parsed standard MIDI file. Times are in seconds. Port of Midi.cs. */
public final class MidiSong {
    public static final class Tone {
        public final int track, channel, pitch, velocity;
        public final double start, end;
        public Tone(int track, int channel, double start, double end, int pitch, int velocity) {
            this.track = track; this.channel = channel; this.start = start; this.end = end;
            this.pitch = pitch; this.velocity = velocity;
        }
        int key() { return track * 16 + channel; }
    }

    public static final class Message {
        public final double time;
        public final int status, data1, data2;
        public Message(double time, int status, int data1, int data2) {
            this.time = time; this.status = status; this.data1 = data1; this.data2 = data2;
        }
    }

    public static final class Part {
        public final String name;
        public final int track, channel;
        Part(String name, int track, int channel) { this.name = name; this.track = track; this.channel = channel; }
        public int key() { return track * 16 + channel; }
        public boolean isDrum() { return channel == 9; }
    }

    public static class FormatException extends Exception {
        public FormatException(String message) { super(message); }
    }

    public final List<Message> messages = new ArrayList<>();
    public final List<Tone> tones = new ArrayList<>();
    public final List<Part> parts = new ArrayList<>();
    public double duration;

    static void need(boolean ok, String message) throws FormatException {
        if (!ok) throw new FormatException(message);
    }

    private static final class Reader {
        final byte[] b;
        int p, end;
        Reader(byte[] b) { this.b = b; end = b.length; }
        int read() throws FormatException {
            need(p < end, "MIDIデータが途中で切れています。");
            return b[p++] & 255;
        }
        long number(int n) throws FormatException {
            long v = 0;
            for (int i = 0; i < n; i++) v = v << 8 | read();
            return v;
        }
        int variable() throws FormatException {
            int v = 0;
            for (int i = 0; i < 4; i++) { int x = read(); v = v << 7 | x & 127; if (x < 128) return v; }
            throw new FormatException("MIDIの可変長数値が不正です。");
        }
        boolean tag(String s) {
            if (p + 4 > b.length) return false;
            for (int i = 0; i < 4; i++) if (b[p + i] != s.charAt(i)) return false;
            return true;
        }
    }

    private static final class Event {
        long tick;
        int track, tempo, status, a, v;
    }

    private static final class Pending {
        final double time; final int velocity;
        Pending(double time, int velocity) { this.time = time; this.velocity = velocity; }
    }

    public static MidiSong parse(byte[] b) throws FormatException {
        need(b.length <= 16 * 1024 * 1024, "MIDIは16MB以内にしてください。");
        Reader r = new Reader(b);
        need(b.length >= 14 && r.tag("MThd"), "標準MIDIファイル（.mid / .midi）を選んでください。");
        r.p = 4;
        long len = r.number(4);
        need(len >= 6 && len <= b.length - 8, "MIDIヘッダーが不正です。");
        int format = (int) r.number(2), tracks = (int) r.number(2), division = (int) r.number(2);
        need(format == 0 || format == 1, "MIDI形式0 / 1に対応しています。形式2は未対応です。");
        need(tracks > 0 && tracks <= 256 && (format != 0 || tracks == 1), "トラック数が不正です（上限256）。");
        need((division & 32768) == 0 && division > 0, "SMPTE時間形式は未対応です。PPQN形式で保存してください。");
        r.p = 8 + (int) len;

        List<Event> events = new ArrayList<>();
        String[] names = new String[tracks];
        Arrays.fill(names, "");
        int count = 0;
        long lastTick = 0;
        for (int tr = 0; tr < tracks; tr++) {
            r.end = b.length;
            need(r.p <= b.length - 8 && r.tag("MTrk"), "MIDIトラックが見つかりません。");
            r.p += 4;
            long size = r.number(4);
            need(size <= b.length - r.p, "MIDIトラックの長さが不正です。");
            r.end = r.p + (int) size;
            int running = 0;
            long tick = 0;
            boolean ended = false;
            while (r.p < r.end) {
                need(++count <= 500000, "MIDIイベントが多すぎます（上限50万）。");
                tick += r.variable();
                int s = r.read();
                if (s < 128) { need(running != 0, "ランニングステータスが不正です。"); r.p--; s = running; }
                if (s == 255) {
                    int type = r.read(), n = r.variable();
                    need(n <= r.end - r.p, "MIDIメタイベントが不正です。");
                    int next = r.p + n;
                    if (type == 81) {
                        need(n == 3, "テンポ情報が不正です。");
                        Event e = new Event();
                        e.tick = tick; e.tempo = (int) r.number(3);
                        need(e.tempo > 0, "テンポは0にできません。");
                        events.add(e);
                    }
                    if (type == 3) names[tr] = decodeName(b, next - n, n);
                    r.p = next;
                    if (type == 47) { need(n == 0, "トラック終端が不正です。"); ended = true; break; }
                    continue;
                }
                if (s == 240 || s == 247) {
                    running = 0;
                    int n = r.variable();
                    need(n <= r.end - r.p, "SysExイベントが不正です。");
                    r.p += n;
                    continue;
                }
                need(s < 240, "対応しないMIDIイベントです。");
                running = s;
                int kind = s & 240;
                Event e = new Event();
                e.tick = tick; e.track = tr; e.status = s; e.a = r.read();
                e.v = kind == 192 || kind == 208 ? 0 : r.read();
                need(e.a < 128 && e.v < 128, "MIDIデータ値が不正です。");
                events.add(e);
            }
            need(ended, "MIDIのトラック終端がありません。");
            lastTick = Math.max(lastTick, tick);
            r.p = r.end;
        }

        // Stable sort keeps file order for events on the same tick.
        events.sort(Comparator.comparingLong(e -> e.tick));
        MidiSong song = new MidiSong();
        double seconds = 0, tempo = 500000;
        long previous = 0;
        Map<Integer, ArrayDeque<Pending>> pending = new HashMap<>();
        for (Event e : events) {
            seconds += (e.tick - previous) * tempo / division / 1e6;
            previous = e.tick;
            if (e.tempo > 0) { tempo = e.tempo; continue; }
            song.messages.add(new Message(seconds, e.status, e.a, e.v));
            int kind = e.status & 240, channel = e.status & 15;
            if (kind != 128 && kind != 144) continue;
            int key = (e.track * 16 + channel) * 128 + e.a;
            ArrayDeque<Pending> queue = pending.get(key);
            if (kind == 144 && e.v > 0) {
                if (queue == null) pending.put(key, queue = new ArrayDeque<>());
                queue.add(new Pending(seconds, e.v));
            } else if (queue != null && !queue.isEmpty()) {
                Pending on = queue.remove();
                if (seconds > on.time) song.tones.add(new Tone(e.track, channel, on.time, seconds, e.a, on.velocity));
            }
        }
        song.duration = seconds + (lastTick - previous) * tempo / division / 1e6;
        need(song.duration <= 7200, "2時間を超えるMIDIは未対応です。");
        for (Map.Entry<Integer, ArrayDeque<Pending>> entry : pending.entrySet()) {
            int key = entry.getKey();
            for (Pending on : entry.getValue()) if (song.duration > on.time)
                song.tones.add(new Tone(key / 2048, key / 128 % 16, on.time, song.duration, key % 128, on.velocity));
        }
        need(!song.tones.isEmpty(), "演奏できるノートがありません。");
        song.tones.sort(Comparator.<Tone>comparingDouble(t -> t.start).thenComparingInt(Tone::key).thenComparingInt(t -> t.pitch));
        Set<Integer> seen = new LinkedHashSet<>();
        for (Tone t : song.tones) if (seen.add(t.key()))
            song.parts.add(new Part(("Tr " + (t.track + 1) + " / Ch " + (t.channel + 1) + " " + names[t.track]).trim()
                    + (t.channel == 9 ? " [ドラム]" : ""), t.track, t.channel));
        return song;
    }

    private static String decodeName(byte[] b, int at, int n) {
        // Japanese MIDI files often carry Shift_JIS names.
        for (Charset c : new Charset[]{StandardCharsets.UTF_8, Charset.forName("Shift_JIS")}) {
            try { return c.newDecoder().decode(ByteBuffer.wrap(b, at, n)).toString().replace('\0', ' '); }
            catch (CharacterCodingException ignored) { }
        }
        return new String(b, at, n, StandardCharsets.ISO_8859_1).replace('\0', ' ');
    }

    /** The highest sounding note over an interval; a held note stays one line. */
    public static final class Line {
        public final double start, end;
        public final Tone tone;
        Line(double start, double end, Tone tone) { this.start = start; this.end = end; this.tone = tone; }
    }

    /** Reduces the chosen parts to one voice. A phone has one motor, so the highest note wins. */
    public List<Line> highestLine(Collection<Integer> partKeys) {
        List<Tone> chosen = new ArrayList<>();
        for (Tone t : tones) if (partKeys == null || partKeys.contains(t.key())) chosen.add(t);
        int n = chosen.size();
        // Even = note on, odd = note off, for tone index / 2.
        Integer[] edges = new Integer[n * 2];
        for (int i = 0; i < edges.length; i++) edges[i] = i;
        Arrays.sort(edges, Comparator.<Integer>comparingDouble(i -> i % 2 == 0 ? chosen.get(i / 2).start : chosen.get(i / 2).end));
        List<List<Tone>> active = new ArrayList<>();
        for (int i = 0; i < 128; i++) active.add(new ArrayList<>());
        List<Line> result = new ArrayList<>();
        Tone current = null;
        double since = 0;
        for (int pos = 0; pos < edges.length; ) {
            double t = time(chosen, edges[pos]);
            while (pos < edges.length && time(chosen, edges[pos]) == t) {
                Tone tone = chosen.get(edges[pos] / 2);
                if (edges[pos] % 2 == 0) active.get(tone.pitch).add(tone); else active.get(tone.pitch).remove(tone);
                pos++;
            }
            Tone top = null;
            for (int p = 127; p >= 0 && top == null; p--) {
                List<Tone> a = active.get(p);
                if (!a.isEmpty()) top = a.get(a.size() - 1);
            }
            if (top == current) continue;
            if (current != null) result.add(new Line(since, t, current));
            current = top;
            since = t;
        }
        return result;
    }

    private static double time(List<Tone> tones, int edge) {
        Tone t = tones.get(edge / 2);
        return edge % 2 == 0 ? t.start : t.end;
    }

    public static double frequency(double note) { return 440 * Math.pow(2, (note - 69) / 12); }

    private static final String[] NAMES = {"C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"};
    public static String noteName(int note) { return NAMES[note % 12] + (note / 12 - 1); }
}
