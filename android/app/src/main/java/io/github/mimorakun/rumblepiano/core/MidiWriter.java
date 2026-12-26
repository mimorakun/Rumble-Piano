package io.github.mimorakun.rumblepiano.core;

import java.io.ByteArrayOutputStream;

/**
 * Rewrites a song as a format 0 file whose tick is exactly 1 ms, with the playback speed and a
 * silent lead-in baked in. Android's own MIDI player then plays it, and its position maps directly to song time.
 */
public final class MidiWriter {
    private MidiWriter() { }

    public static byte[] write(MidiSong song, double speed, int leadMs) {
        ByteArrayOutputStream t = new ByteArrayOutputStream();
        put(t, 0, 255, 81, 3, 0x0F, 0x42, 0x40); // 1,000,000 us per quarter note
        // An inaudible note marks the start, so a player that trims leading silence keeps the lead-in.
        put(t, 0, 144, 24, 1);
        put(t, 10, 128, 24, 0);
        long last = 10;
        for (MidiSong.Message m : song.messages) {
            long at = Math.max(last, leadMs + Math.round(m.time / speed * 1000));
            variable(t, at - last);
            last = at;
            t.write(m.status);
            t.write(m.data1);
            int kind = m.status & 240;
            if (kind != 192 && kind != 208) t.write(m.data2);
        }
        variable(t, Math.max(0, leadMs + Math.round(song.duration / speed * 1000) - last) + 500);
        put(t, 255, 47, 0);
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        put(out, 'M', 'T', 'h', 'd', 0, 0, 0, 6, 0, 0, 0, 1, 1000 >> 8, 1000 & 255, 'M', 'T', 'r', 'k');
        int n = t.size();
        put(out, n >>> 24, n >>> 16, n >>> 8, n);
        out.write(t.toByteArray(), 0, n);
        return out.toByteArray();
    }

    private static void put(ByteArrayOutputStream o, int... bytes) { for (int b : bytes) o.write(b); }

    private static void variable(ByteArrayOutputStream o, long v) {
        for (int shift = 21; shift > 0; shift -= 7) if (v >>> shift != 0) o.write((int) (v >>> shift & 127 | 128));
        o.write((int) (v & 127));
    }
}
