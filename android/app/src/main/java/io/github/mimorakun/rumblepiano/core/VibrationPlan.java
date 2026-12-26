package io.github.mimorakun.rumblepiano.core;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * A song compiled into vibration commands. Starting a vibration takes a variable amount of time on
 * a phone, so notes and pulses are handed over in chunks that the system plays by itself.
 */
public final class VibrationPlan {
    public static final int CONTINUOUS = 0, PULSE = 1, FREQUENCY = 2;
    static final int MAX_ENTRIES = 2000, MAX_CHUNK_MS = 10000, RESYNC_GAP_MS = 250, NOTE_GAP_MS = 15;

    public static final class Settings {
        public int mode = CONTINUOUS;
        /** 0...1 */
        public double power = 0.8, duty = 0.5;
        public int octavesDown = 2;
        public double speed = 1;
        /** Range the motor can play; used by FREQUENCY. */
        public double minHz = 60, maxHz = 300;
        /** Express pitch as strength in CONTINUOUS mode, for the keyboard and text scores. */
        public boolean pitchAsStrength;
    }

    /** Either a waveform (timings/amplitudes) or a single tone (hz, amplitudes[0], timings[0]). */
    public static final class Chunk {
        public final long startMs;
        public final long[] timings;
        public final int[] amplitudes;
        public final double hz;
        Chunk(long startMs, long[] timings, int[] amplitudes, double hz) {
            this.startMs = startMs; this.timings = timings; this.amplitudes = amplitudes; this.hz = hz;
        }
        public boolean isTone() { return hz > 0; }
        public long lengthMs() { long n = 0; for (long t : timings) n += t; return n; }

        /** The part left after skipping the first ms, or null when nothing audible is left. */
        public Chunk skip(long ms) {
            if (ms <= 0) return this;
            int i = 0;
            long left = ms;
            while (i < timings.length && timings[i] <= left) left -= timings[i++];
            if (i == timings.length) return null;
            long[] t = Arrays.copyOfRange(timings, i, timings.length);
            int[] a = Arrays.copyOfRange(amplitudes, i, amplitudes.length);
            t[0] -= left;
            for (int v : a) if (v > 0) return new Chunk(startMs + ms, t, a, hz);
            return null;
        }
    }

    public final List<Chunk> chunks = new ArrayList<>();
    private final List<long[]> points = new ArrayList<>(); // {time ms, amplitude}

    private VibrationPlan() { }

    public static VibrationPlan build(List<MidiSong.Line> lines, Settings s) {
        VibrationPlan plan = new VibrationPlan();
        for (int i = 0; i < lines.size(); i++) {
            MidiSong.Line n = lines.get(i);
            double start = n.start / s.speed * 1000, end = n.end / s.speed * 1000;
            // Separate notes that touch, or a legato line would blur into one long buzz.
            boolean touches = i + 1 < lines.size() && lines.get(i + 1).start / s.speed * 1000 - end < NOTE_GAP_MS;
            if (touches && end - start > NOTE_GAP_MS * 4) end -= NOTE_GAP_MS;
            double strength = s.power * n.tone.velocity / 127;
            if (s.pitchAsStrength) strength = s.power * (s.mode == CONTINUOUS ? Score.strengthFor(n.tone.pitch) : 1);
            int amplitude = strength <= 0 ? 0 : Math.max(1, Math.min(255, (int) Math.round(strength * 255)));
            if (amplitude == 0) continue;
            if (s.mode == FREQUENCY) {
                long at = Math.round(start), length = Math.round(end) - at;
                if (length > 0) plan.chunks.add(new Chunk(at, new long[]{length}, new int[]{amplitude},
                        fold(MidiSong.frequency(n.tone.pitch), s.minHz, s.maxHz)));
            } else if (s.mode == PULSE) {
                double period = 1000 / (MidiSong.frequency(n.tone.pitch) / (1 << s.octavesDown));
                for (int k = 0; start + k * period < end; k++) {
                    double on = start + k * period;
                    plan.pulse(on, Math.min(end, on + period * s.duty), amplitude);
                }
            } else {
                plan.pulse(start, end, amplitude);
            }
        }
        if (s.mode != FREQUENCY) plan.split();
        return plan;
    }

    /** Moves a pitch by whole octaves into the motor's range, keeping the note name when possible. */
    public static double fold(double hz, double min, double max) {
        while (hz > max) hz /= 2;
        while (hz < min) hz *= 2;
        return Math.min(max, hz);
    }

    /** Rounds absolute times, not durations, so that errors never add up into a wrong pitch. */
    private void pulse(double onMs, double offMs, int amplitude) {
        long on = Math.round(onMs), off = Math.max(on + 1, Math.round(offMs));
        if (!points.isEmpty()) {
            long[] last = points.get(points.size() - 1);
            if (on <= last[0]) {
                if (off <= last[0]) return;
                on = last[0];
                points.remove(points.size() - 1);
                // No room for a gap: extend the running vibration instead of restarting it.
                if (!points.isEmpty() && points.get(points.size() - 1)[1] == amplitude) {
                    points.add(new long[]{off, 0});
                    return;
                }
            }
        }
        points.add(new long[]{on, amplitude});
        points.add(new long[]{off, 0});
    }

    private void split() {
        int first = 0;
        for (int i = 1; i <= points.size(); i++) {
            boolean cut = i == points.size();
            if (!cut) {
                long[] p = points.get(i), before = points.get(i - 1);
                boolean starts = p[1] > 0 && before[1] == 0;
                cut = starts && (p[0] - before[0] >= RESYNC_GAP_MS || i - first >= MAX_ENTRIES
                        || p[0] - points.get(first)[0] >= MAX_CHUNK_MS);
            }
            if (!cut || i == first) continue;
            // The last point is always "off", so it only marks the end.
            int n = i - first - 1;
            long[] timings = new long[n];
            int[] amplitudes = new int[n];
            for (int k = 0; k < n; k++) {
                timings[k] = points.get(first + k + 1)[0] - points.get(first + k)[0];
                amplitudes[k] = (int) points.get(first + k)[1];
            }
            chunks.add(new Chunk(points.get(first)[0], timings, amplitudes, 0));
            first = i;
        }
        points.clear();
    }
}
