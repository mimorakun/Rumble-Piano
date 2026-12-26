import io.github.mimorakun.rumblepiano.core.*;
import java.util.*;

/** Plain Java tests of the playback logic: ./test.sh */
public class CoreTest {
    static void need(boolean ok, String why) { if (!ok) throw new AssertionError(why); }
    interface Body { void run() throws Exception; }
    static boolean rejects(Body b) throws Exception { try { b.run(); return false; } catch (MidiSong.FormatException e) { return true; } }
    static byte[] file(int format, int[]... tracks) {
        java.io.ByteArrayOutputStream o = new java.io.ByteArrayOutputStream();
        for (int b : new int[]{77, 84, 104, 100, 0, 0, 0, 6, 0, format, 0, tracks.length, 1, 224}) o.write(b);
        for (int[] t : tracks) {
            for (int b : new int[]{77, 84, 114, 107, 0, 0, t.length >> 8, t.length & 255}) o.write(b);
            for (int b : t) o.write(b);
        }
        return o.toByteArray();
    }
    static final int[] TEMPO = {0, 255, 81, 3, 7, 161, 32, 131, 96, 255, 81, 3, 15, 66, 64, 131, 96, 255, 47, 0};
    static final int[] NOTES = {0, 144, 60, 100, 129, 112, 64, 80, 129, 112, 60, 0, 131, 96, 64, 0, 0, 255, 47, 0};

    static void midi() throws Exception {
        MidiSong s = MidiSong.parse(file(1, TEMPO, NOTES));
        need(s.tones.size() == 2 && Math.abs(s.duration - 1.5) < 1e-8, "tempo map, running status");
        List<MidiSong.Line> l = s.highestLine(null);
        need(l.size() == 2 && l.get(0).tone.pitch == 60 && l.get(1).tone.pitch == 64, "highest note; held note stays whole");
        need(Math.abs(l.get(0).end - .25) < 1e-8 && Math.abs(l.get(1).end - 1.5) < 1e-8, "timing across tempo change");
        MidiSong one = MidiSong.parse(file(0, new int[]{0, 153, 36, 100, 0, 144, 61, 100, 131, 96, 128, 61, 0, 0, 137, 36, 0, 0, 255, 47, 0}));
        need(one.parts.size() == 2, "parts");
        for (MidiSong.Part p : one.parts)
            need(one.highestLine(Collections.singleton(p.key())).get(0).tone.pitch == (p.isDrum() ? 36 : 61), "part selection");
        need(one.highestLine(Collections.emptySet()).isEmpty(), "no parts");
        MidiSong o = new MidiSong();
        o.tones.add(new MidiSong.Tone(0, 0, .5, 2, 60, 100)); o.tones.add(new MidiSong.Tone(0, 0, 1, 1.5, 72, 100));
        l = o.highestLine(null);
        need(l.size() == 3 && l.get(0).start == .5 && l.get(1).tone.pitch == 72 && l.get(2).tone.pitch == 60, "lower note resumes");
        byte[] smpte = file(0, NOTES); smpte[12] = (byte) 255;
        for (byte[] b : new byte[][]{{}, file(2, NOTES), smpte, Arrays.copyOf(file(0, NOTES), 30), file(0, new int[]{0, 60, 100, 0, 255, 47, 0}),
                file(0, new int[]{0, 255, 81, 3, 0, 0, 0, 0, 255, 47, 0})}) need(rejects(() -> MidiSong.parse(b)), "invalid input");
        byte[] good = file(1, TEMPO, NOTES);
        for (int i = 0; i < good.length; i++) for (int v : new int[]{0, 127, 128, 255}) {
            byte[] b = good.clone(); b[i] = (byte) v;
            try { MidiSong.parse(b); } catch (MidiSong.FormatException ignored) { }
        }
    }

    static void writer() throws Exception {
        MidiSong s = MidiSong.parse(file(1, TEMPO, NOTES));
        for (double speed : new double[]{.5, 1, 2}) {
            MidiSong w = MidiSong.parse(MidiWriter.write(s, speed, 600));
            need(w.tones.size() == s.tones.size() + 1, "all notes plus the marker");
            for (int i = 0; i < s.tones.size(); i++) {
                MidiSong.Tone a = s.tones.get(i), b = w.tones.get(i + 1);
                need(a.pitch == b.pitch && a.velocity == b.velocity && Math.abs(.6 + a.start / speed - b.start) < .0011
                        && Math.abs(.6 + a.end / speed - b.end) < .0011, "note times");
            }
            need(Math.abs(w.duration - (.6 + 1.5 / speed + .5)) < .0011, "length");
        }
        MidiSong far = new MidiSong(); far.duration = 7200;
        far.messages.add(new MidiSong.Message(7000, 144, 60, 90)); far.messages.add(new MidiSong.Message(7001, 192, 5, 0));
        MidiSong p = MidiSong.parse(MidiWriter.write(far, 2, 0));
        need(Math.abs(p.duration - 3600.5) < .002 && p.messages.get(3).status == 192, "long deltas, program change");
    }

    static void score() throws Exception {
        MidiSong s = Score.parse("C4:2 R:0.5\r\nド↑　ミ");
        need(s.tones.size() == 3 && s.duration == 4.5 && s.tones.get(1).pitch == 72 && s.tones.get(2).pitch == 64, "parse");
        for (String t : Score.PRESETS) Score.parse(t);
        for (String t : new String[]{"", "R", "X4", "C4:0", "C4:NaN", "C4:Infinity", "C4:1:2", "C4:", "C4:x"}) need(rejects(() -> Score.parse(t)), "accepted " + t);
        need(Score.strengthFor(72) == 1 && Score.strengthFor(60) < .2, "strength");
    }

    static void check(VibrationPlan p) {
        long end = -1;
        for (VibrationPlan.Chunk c : p.chunks) {
            need(c.startMs >= end && c.timings.length == c.amplitudes.length && c.timings.length > 0, "chunk order");
            need(c.timings.length <= VibrationPlanLimits.ENTRIES + 2, "chunk size " + c.timings.length);
            for (int i = 0; i < c.timings.length; i++) need(c.timings[i] > 0 && c.amplitudes[i] >= 0 && c.amplitudes[i] <= 255, "values");
            need(c.amplitudes[0] > 0 && c.amplitudes[c.amplitudes.length - 1] > 0, "starts and ends on");
            end = c.startMs + c.lengthMs();
        }
    }
    static class VibrationPlanLimits { static final int ENTRIES = 2000; }

    static void plan() throws Exception {
        VibrationPlan.Settings s = new VibrationPlan.Settings(); s.power = 1;
        MidiSong o = new MidiSong();
        o.tones.add(new MidiSong.Tone(0, 0, 0, .5, 69, 127)); o.tones.add(new MidiSong.Tone(0, 0, .5, 1, 69, 64)); o.tones.add(new MidiSong.Tone(0, 0, 2, 3, 60, 127));
        VibrationPlan p = VibrationPlan.build(o.highestLine(null), s); check(p);
        need(p.chunks.size() == 2, "splits at rests");
        need(Arrays.equals(p.chunks.get(0).timings, new long[]{485, 15, 500}) && Arrays.equals(p.chunks.get(0).amplitudes, new int[]{255, 0, 129}), "touching notes are separated; velocity");
        need(p.chunks.get(1).startMs == 2000, "start");
        s.speed = 2; p = VibrationPlan.build(o.highestLine(null), s);
        need(p.chunks.get(1).startMs == 1000 && p.chunks.get(1).lengthMs() == 500, "speed"); s.speed = 1;
        VibrationPlan.Chunk c = VibrationPlan.build(o.highestLine(null), s).chunks.get(0);
        need(Arrays.equals(c.skip(490).timings, new long[]{10, 500}) && c.skip(490).startMs == 490 && c.skip(1000) == null && c.skip(0) == c, "resume in the middle");
        s.mode = VibrationPlan.PULSE;
        for (int octaves = 0; octaves <= 4; octaves++) for (double duty : new double[]{.1, .5, .9}) {
            s.octavesDown = octaves; s.duty = duty;
            MidiSong a = new MidiSong(); a.tones.add(new MidiSong.Tone(0, 0, .0033, 60, 60, 127));
            p = VibrationPlan.build(a.highestLine(null), s); check(p);
            long on = 0; for (VibrationPlan.Chunk k : p.chunks) for (int v : k.amplitudes) if (v > 0) on++;
            double hz = MidiSong.frequency(60) / (1 << octaves);
            if (octaves >= 2 || duty == .5) need(Math.abs(on / 60.0 - hz) < hz * .005, "pulse rate " + on / 60.0 + " vs " + hz + " duty " + duty);
        }
        s.mode = VibrationPlan.FREQUENCY; s.minHz = 80; s.maxHz = 250;
        p = VibrationPlan.build(o.highestLine(null), s); check(p);
        need(p.chunks.size() == 3 && Math.abs(p.chunks.get(0).hz - 220) < 1e-6 && Math.abs(p.chunks.get(2).hz - 130.8128) < .001, "octave folding");
        need(VibrationPlan.fold(440, 150, 170) == 170 && VibrationPlan.fold(10, 80, 250) == 80, "narrow range stays inside");
        s.power = 0; need(VibrationPlan.build(o.highestLine(null), s).chunks.isEmpty(), "zero power");
        s.power = 1; s.mode = VibrationPlan.CONTINUOUS; s.pitchAsStrength = true;
        p = VibrationPlan.build(Score.parse("C4 C5").highestLine(null), s);
        int[] a = p.chunks.get(0).amplitudes; need(a[0] < 60 && a[a.length - 1] == 255, "pitch as strength");
        // Random dense music must always give valid chunks.
        Random r = new Random(1);
        for (int n = 0; n < 200; n++) {
            MidiSong m = new MidiSong();
            for (int i = 0; i < 200; i++) { double at = r.nextDouble() * 20; m.tones.add(new MidiSong.Tone(r.nextInt(3), 0, at, at + .001 + r.nextDouble() * r.nextDouble() * 3, r.nextInt(128), 1 + r.nextInt(127))); }
            s.mode = n % 3; s.octavesDown = r.nextInt(5); s.duty = .1 + r.nextDouble() * .8; s.speed = .25 + r.nextDouble() * 2; s.pitchAsStrength = false;
            check(VibrationPlan.build(m.highestLine(Arrays.asList(0, 16)), s));
        }
    }

    public static void main(String[] x) throws Exception {
        midi(); System.out.println("PASS  MIDI解析"); writer(); System.out.println("PASS  再生用MIDIの書き出し");
        score(); System.out.println("PASS  テキスト楽譜"); plan(); System.out.println("PASS  振動パターン");
    }
}
