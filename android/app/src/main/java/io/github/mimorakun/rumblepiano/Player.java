package io.github.mimorakun.rumblepiano;

import android.content.Context;
import android.media.AudioAttributes;
import android.media.MediaPlayer;
import android.media.MediaTimestamp;
import android.os.Build;
import android.os.SystemClock;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.util.List;

import io.github.mimorakun.rumblepiano.core.MidiSong;
import io.github.mimorakun.rumblepiano.core.MidiWriter;
import io.github.mimorakun.rumblepiano.core.VibrationPlan;

/** Plays a song's sound and its vibration plan on one clock, which follows the sound when there is any. */
final class Player {
    private static final int LEAD_MS = 600, STALL_MS = 4000;
    private final Object lock = new Object();
    private final Motor motor;
    private final List<VibrationPlan.Chunk> chunks;
    private final long offsetMs;
    private final double durationMs;
    private final MediaPlayer sound;
    private final File soundFile;
    private Thread thread;
    private boolean stopped, paused, complete, soundEnded, moving;
    private String error = "";
    private int next;
    // Song position anchorMs was true at anchorNanos.
    private double anchorMs;
    private long anchorNanos, startedNanos;

    /** Positions are in played milliseconds, after the speed is applied. offsetMs > 0 delays vibration. */
    Player(Context context, Motor motor, MidiSong song, VibrationPlan plan, double speed, long offsetMs, boolean withSound) throws IOException {
        this.motor = motor;
        this.chunks = plan.chunks;
        this.offsetMs = offsetMs;
        durationMs = song.duration / speed * 1000;
        anchorMs = -LEAD_MS;
        if (!withSound) { sound = null; soundFile = null; return; }
        soundFile = File.createTempFile("song", ".mid", context.getCacheDir());
        MediaPlayer m = new MediaPlayer();
        try {
            try (FileOutputStream out = new FileOutputStream(soundFile)) { out.write(MidiWriter.write(song, speed, LEAD_MS)); }
            m.setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build());
            m.setOnCompletionListener(p -> { synchronized (lock) { if (!soundEnded) { readClock(); soundEnded = true; } } });
            m.setOnErrorListener((p, what, extra) -> { fail("端末のMIDI音源でエラーが起きました（" + what + "）。"); return true; });
            m.setDataSource(soundFile.getPath());
            m.prepare();
        } catch (IOException | RuntimeException e) {
            m.release();
            soundFile.delete();
            throw new IOException("端末のMIDI音源で再生できません。「音を鳴らす」をOFFにすると振動のみで再生できます。", e);
        }
        sound = m;
    }

    void start() {
        synchronized (lock) {
            startedNanos = anchorNanos = SystemClock.elapsedRealtimeNanos();
            if (sound != null) sound.start();
        }
        thread = new Thread(this::run, "Vibration");
        thread.setPriority(Thread.MAX_PRIORITY);
        thread.start();
    }

    private void fail(String message) {
        synchronized (lock) { if (error.isEmpty()) error = message; complete = true; motor.stop(); lock.notifyAll(); }
    }

    /** Current position in ms. Call with the lock held. */
    private double readClock() {
        long now = SystemClock.elapsedRealtimeNanos();
        if (paused) return anchorMs;
        double guess = anchorMs + (now - anchorNanos) / 1e6;
        if (sound != null && !soundEnded) {
            double heard;
            MediaTimestamp t = Build.VERSION.SDK_INT >= 29 ? sound.getTimestamp() : null;
            if (Build.VERSION.SDK_INT >= 29 && t != null && t.getMediaClockRate() > 0) {
                heard = t.getAnchorMediaTimeUs() / 1000.0 + (System.nanoTime() - t.getAnchorSystemNanoTime()) / 1e6 * t.getMediaClockRate();
            } else {
                heard = sound.getCurrentPosition();
            }
            heard -= LEAD_MS;
            // Until the sound device actually starts, time stands still.
            if (!moving) { if (heard <= -LEAD_MS) guess = -LEAD_MS; else { moving = true; guess = heard; } }
            // Follow jumps at once, smooth out small reporting errors.
            guess = Math.abs(heard - guess) > 40 ? heard : guess + (heard - guess) * 0.1;
        }
        anchorMs = guess;
        anchorNanos = now;
        return guess;
    }

    private void run() {
        try {
            synchronized (lock) {
                while (!stopped && !complete) {
                    if (paused) { lock.wait(); continue; }
                    double now = readClock();
                    if (sound != null && !moving && SystemClock.elapsedRealtimeNanos() - startedNanos > STALL_MS * 1000000L) {
                        fail("端末のMIDI音源が始まりません。「音を鳴らす」をOFFにすると振動のみで再生できます。");
                        return;
                    }
                    double vibrationNow = now - offsetMs;
                    if (now >= durationMs && vibrationNow >= durationMs) { complete = true; motor.stop(); return; }
                    double wait = 50;
                    if (next < chunks.size()) {
                        VibrationPlan.Chunk c = chunks.get(next);
                        double left = c.startMs - vibrationNow;
                        if (left <= 0.5) {
                            next++;
                            // When late or resuming, play only what remains.
                            c = c.skip(left < -5 ? Math.round(-left) : 0);
                            if (c != null) motor.play(c);
                            continue;
                        }
                        wait = Math.min(wait, left);
                    }
                    long nanos = (long) (wait * 1e6);
                    lock.wait(nanos / 1000000, (int) (nanos % 1000000));
                }
            }
        } catch (InterruptedException ignored) {
        } catch (RuntimeException e) {
            fail("再生を続けられません: " + e.getMessage());
        }
    }

    void togglePause() {
        synchronized (lock) {
            if (stopped || complete) return;
            if (!paused) {
                readClock();
                paused = true;
                motor.stop();
                if (sound != null && !soundEnded) sound.pause();
            } else {
                paused = false;
                startedNanos = anchorNanos = SystemClock.elapsedRealtimeNanos();
                if (sound != null && !soundEnded) sound.start();
                // Restart from the chunk that contains the current position.
                next = 0;
                while (next < chunks.size() && chunks.get(next).startMs + chunks.get(next).lengthMs() <= anchorMs - offsetMs) next++;
            }
            lock.notifyAll();
        }
    }

    boolean isPaused() { synchronized (lock) { return paused; } }
    boolean isComplete() { synchronized (lock) { return complete; } }
    String error() { synchronized (lock) { return error; } }
    double positionMs() {
        synchronized (lock) {
            double t = paused || (sound != null && !moving) ? anchorMs : anchorMs + (SystemClock.elapsedRealtimeNanos() - anchorNanos) / 1e6;
            return Math.max(0, Math.min(durationMs, t));
        }
    }
    double durationMs() { return durationMs; }

    void stop() {
        synchronized (lock) { stopped = true; lock.notifyAll(); }
        if (thread != null) try { thread.join(1000); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        motor.stop();
        synchronized (lock) { soundEnded = true; }
        if (sound != null) { sound.release(); soundFile.delete(); }
    }
}
