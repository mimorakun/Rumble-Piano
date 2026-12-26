package io.github.mimorakun.rumblepiano;

import android.annotation.SuppressLint;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.view.MotionEvent;
import android.view.View;

/** One octave of piano keys, C4 to C5. Sliding a finger moves between notes. */
@SuppressLint("ViewConstructor")
final class KeyboardView extends View {
    interface Listener { void onKey(int pitch); }
    private static final int[] WHITE = {60, 62, 64, 65, 67, 69, 71, 72};
    private static final int[] BLACK = {61, 63, 0, 66, 68, 70, 0}; // after each white key
    private static final String[] NAMES = {"ド", "レ", "ミ", "ファ", "ソ", "ラ", "シ", "ド"};
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Listener listener;
    private int touched = -1, lit = -1;

    KeyboardView(Context context, Listener listener) {
        super(context);
        this.listener = listener;
        setContentDescription("鍵盤 C4からC5");
    }

    void light(int pitch) { if (pitch != lit) { lit = pitch; invalidate(); } }

    @Override protected void onDraw(Canvas c) {
        float d = getResources().getDisplayMetrics().density, w = getWidth() / 8f, h = getHeight();
        paint.setTextAlign(Paint.Align.CENTER);
        for (int i = 0; i < 8; i++) {
            paint.setColor(lit == WHITE[i] ? Ui.ACTIVE : 0xFFE9EEF5);
            c.drawRoundRect(i * w + d, 0, (i + 1) * w - d, h, 6 * d, 6 * d, paint);
            paint.setColor(lit == WHITE[i] ? 0xFFFFFFFF : 0xFF3B4A60);
            paint.setTextSize(14 * d);
            c.drawText(NAMES[i], (i + .5f) * w, h - 14 * d, paint);
        }
        for (int i = 0; i < 7; i++) if (BLACK[i] > 0) {
            paint.setColor(lit == BLACK[i] ? Ui.ACTIVE : 0xFF253345);
            c.drawRoundRect((i + .7f) * w, 0, (i + 1.3f) * w, h * .58f, 5 * d, 5 * d, paint);
        }
    }

    private int pitchAt(float x, float y) {
        if (x < 0 || y < 0 || x >= getWidth() || y >= getHeight()) return -1;
        float at = x / (getWidth() / 8f);
        if (y < getHeight() * .58f) {
            int left = (int) Math.floor(at - .7f);
            if (left >= 0 && left < 7 && BLACK[left] > 0 && at <= left + 1.3f) return BLACK[left];
        }
        return WHITE[(int) at];
    }

    @SuppressLint("ClickableViewAccessibility")
    @Override public boolean onTouchEvent(MotionEvent e) {
        int a = e.getActionMasked();
        int pitch = a == MotionEvent.ACTION_UP || a == MotionEvent.ACTION_CANCEL ? -1 : pitchAt(e.getX(), e.getY());
        if (a == MotionEvent.ACTION_DOWN) getParent().requestDisallowInterceptTouchEvent(true);
        if (pitch != touched) { touched = pitch; listener.onKey(pitch); }
        return true;
    }
}
