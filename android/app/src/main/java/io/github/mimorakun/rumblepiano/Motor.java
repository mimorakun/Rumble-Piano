package io.github.mimorakun.rumblepiano;

import android.annotation.TargetApi;
import android.content.Context;
import android.media.AudioAttributes;
import android.os.Build;
import android.os.VibrationAttributes;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.os.VibratorManager;
import android.os.vibrator.VibratorEnvelopeEffectInfo;
import android.os.vibrator.VibratorFrequencyProfile;

import io.github.mimorakun.rumblepiano.core.VibrationPlan;

/** The phone's vibration motor. */
final class Motor {
    private final Vibrator vibrator;
    final boolean available, hasStrength;
    /** Non-zero when the phone can vibrate at a requested frequency (Android 16 and supported hardware). */
    final double minHz, maxHz;
    private final long minPointMs, maxPointMs;
    private final int maxPoints;

    Motor(Context context) {
        if (Build.VERSION.SDK_INT >= 31) {
            vibrator = context.getSystemService(VibratorManager.class).getDefaultVibrator();
        } else {
            vibrator = context.getSystemService(Vibrator.class);
        }
        available = vibrator != null && vibrator.hasVibrator();
        hasStrength = available && vibrator.hasAmplitudeControl();
        double[] range = null;
        if (available && Build.VERSION.SDK_INT >= 36) range = Api36.range(vibrator);
        minHz = range == null ? 0 : range[0];
        maxHz = range == null ? 0 : range[1];
        minPointMs = range == null ? 0 : (long) range[2];
        maxPointMs = range == null ? 0 : (long) range[3];
        maxPoints = range == null ? 0 : (int) range[4];
    }

    boolean hasFrequency() { return maxHz > 0; }

    String describe() {
        if (!available) return "○ この端末には振動モーターがありません";
        String s = "● モーター: " + (hasStrength ? "強弱に対応" : "強弱なし（ON/OFFのみ）");
        if (hasFrequency()) s += " · 周波数指定 " + Math.round(minHz) + "〜" + Math.round(maxHz) + " Hz";
        if (Build.VERSION.SDK_INT >= 34) {
            float hz = vibrator.getResonantFrequency();
            if (hz > 0) s += " · 最も強い高さ " + Math.round(hz) + " Hz"; // NaN when unknown
        }
        return s;
    }

    void play(VibrationPlan.Chunk c) {
        if (!available) return;
        VibrationEffect effect = null;
        if (c.isTone() && hasFrequency() && c.lengthMs() >= minPointMs * 2) {
            effect = Api36.tone(c.hz, c.amplitudes[0] / 255f, c.lengthMs(), minPointMs, maxPointMs, maxPoints);
        }
        if (effect == null) effect = VibrationEffect.createWaveform(c.timings, c.amplitudes, -1);
        if (Build.VERSION.SDK_INT >= 33) {
            vibrator.vibrate(effect, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_MEDIA));
        } else {
            vibrator.vibrate(effect, new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_GAME)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build());
        }
    }

    void stop() { if (available) vibrator.cancel(); }

    /** Kept separate so older phones never load the Android 16 classes. */
    @TargetApi(36)
    private static final class Api36 {
        /** {min Hz, max Hz, min point ms, max point ms, max points} or null. */
        static double[] range(Vibrator v) {
            if (!v.areEnvelopeEffectsSupported()) return null;
            VibratorFrequencyProfile p = v.getFrequencyProfile();
            VibratorEnvelopeEffectInfo info = v.getEnvelopeEffectInfo();
            if (p == null || info == null || !(p.getMaxFrequencyHz() > p.getMinFrequencyHz()) || info.getMaxSize() < 3) return null;
            return new double[]{p.getMinFrequencyHz(), p.getMaxFrequencyHz(), info.getMinControlPointDurationMillis(),
                    info.getMaxControlPointDurationMillis(), info.getMaxSize()};
        }

        static VibrationEffect tone(double hz, float amplitude, long ms, long min, long max, int points) {
            VibrationEffect.WaveformEnvelopeBuilder b = new VibrationEffect.WaveformEnvelopeBuilder();
            float f = (float) hz;
            b.setInitialFrequencyHz(f);
            b.addControlPoint(amplitude, f, min);
            long hold = ms - min * 2;
            int left = points - 2;
            while (hold >= min && left-- > 0) {
                long step = Math.min(max, hold);
                if (hold - step > 0 && hold - step < min && step - min >= min) step -= min;
                b.addControlPoint(amplitude, f, step);
                hold -= step;
            }
            b.addControlPoint(0, f, min);
            return b.build();
        }
    }
}
