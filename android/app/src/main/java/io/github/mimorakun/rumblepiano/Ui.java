package io.github.mimorakun.rumblepiano;

import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.view.Gravity;
import android.view.View;
import android.widget.AdapterView;
import android.widget.ArrayAdapter;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.SeekBar;
import android.widget.Spinner;
import android.widget.TextView;

import java.util.function.IntConsumer;
import java.util.function.IntFunction;

/** Small view helpers in the colors of the desktop versions. */
final class Ui {
    static final int BACK = 0xFF121722, PANEL = 0xFF1D2534, KEY = 0xFF253345, BORDER = 0xFF43556E, ACTIVE = 0xFF1A8474, DIM = 0xFFA0AEC2;
    private Ui() { }

    static int dp(Context c, float v) { return Math.round(v * c.getResources().getDisplayMetrics().density); }

    static GradientDrawable box(Context c, int color, int border) {
        GradientDrawable g = new GradientDrawable();
        g.setColor(color);
        g.setCornerRadius(dp(c, 8));
        if (border != 0) g.setStroke(dp(c, 1), border);
        return g;
    }

    static TextView text(Context c, String s, float sp, int color, boolean bold) {
        TextView t = new TextView(c);
        t.setText(s); t.setTextSize(sp); t.setTextColor(color);
        if (bold) t.setTypeface(Typeface.DEFAULT_BOLD);
        return t;
    }

    static Button button(Context c, String s, int color, Runnable action) {
        Button b = new Button(c, null, android.R.attr.borderlessButtonStyle);
        b.setText(s); b.setTextColor(new ColorStateList(new int[][]{{-android.R.attr.state_enabled}, {}}, new int[]{0xFF66758A, 0xFFFFFFFF}));
        b.setTextSize(15); b.setAllCaps(false); b.setSingleLine(true);
        b.setPadding(dp(c, 6), 0, dp(c, 6), 0);
        b.setMinimumWidth(0); b.setMinWidth(0);
        b.setBackground(new RippleDrawable(ColorStateList.valueOf(0x40FFFFFF), box(c, color, BORDER), null));
        b.setOnClickListener(v -> action.run());
        return b;
    }

    static Spinner spinner(Context c, String[] items, int selected, IntConsumer changed) {
        Spinner s = new Spinner(c);
        s.setBackground(box(c, KEY, BORDER));
        setItems(s, items, selected);
        s.setOnItemSelectedListener(new AdapterView.OnItemSelectedListener() {
            private int last = selected;
            @Override public void onItemSelected(AdapterView<?> p, View v, int i, long id) { if (i != last) { last = i; changed.accept(i); } }
            @Override public void onNothingSelected(AdapterView<?> p) { }
        });
        return s;
    }

    static void setItems(Spinner s, String[] items, int selected) {
        ArrayAdapter<String> a = new ArrayAdapter<>(s.getContext(), android.R.layout.simple_spinner_item, items);
        a.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item);
        s.setAdapter(a);
        s.setSelection(selected, false);
    }

    static LinearLayout row(Context c, int gapDp, Object... viewsAndWeights) {
        LinearLayout r = new LinearLayout(c);
        r.setGravity(Gravity.CENTER_VERTICAL);
        for (int i = 0; i < viewsAndWeights.length; i += 2) {
            float weight = ((Number) viewsAndWeights[i + 1]).floatValue();
            LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(weight > 0 ? 0 : LinearLayout.LayoutParams.WRAP_CONTENT, dp(c, 46), weight);
            if (i > 0) p.leftMargin = dp(c, gapDp);
            View v = (View) viewsAndWeights[i];
            if (v instanceof TextView && !(v instanceof Button)) ((TextView) v).setGravity(Gravity.CENTER_VERTICAL);
            r.addView(v, p);
        }
        return r;
    }

    /** A labeled slider that shows its value. */
    static final class Slider extends LinearLayout {
        private final TextView label;
        private final SeekBar bar;
        private int min, step;
        private String name;
        private IntFunction<String> format;

        Slider(Context c, IntConsumer changed) {
            super(c);
            setOrientation(VERTICAL);
            label = text(c, "", 14, 0xFFFFFFFF, false);
            bar = new SeekBar(c);
            bar.setProgressTintList(ColorStateList.valueOf(0xFF35B7A3));
            bar.setThumbTintList(ColorStateList.valueOf(0xFFFFFFFF));
            addView(label);
            addView(bar, new LayoutParams(LayoutParams.MATCH_PARENT, dp(c, 34)));
            bar.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
                @Override public void onProgressChanged(SeekBar b, int p, boolean user) { show(); if (user) changed.accept(value()); }
                @Override public void onStartTrackingTouch(SeekBar b) { }
                @Override public void onStopTrackingTouch(SeekBar b) { }
            });
        }
        Slider set(String name, int min, int max, int step, int value, IntFunction<String> format) {
            this.name = name; this.min = min; this.step = step; this.format = format;
            bar.setMax((max - min) / step);
            bar.setProgress((Math.max(min, Math.min(max, value)) - min) / step);
            bar.setContentDescription(name);
            show();
            return this;
        }
        int value() { return min + bar.getProgress() * step; }
        private void show() { if (format != null) label.setText(name + "  " + format.apply(value())); }
    }
}
