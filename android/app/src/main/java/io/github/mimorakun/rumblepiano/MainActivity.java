package io.github.mimorakun.rumblepiano;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.content.SharedPreferences;
import android.database.Cursor;
import android.graphics.Insets;
import android.media.AudioManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.OpenableColumns;
import android.view.Gravity;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowManager;
import android.view.inputmethod.InputMethodManager;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.ScrollView;
import android.widget.Spinner;
import android.widget.TextView;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

import io.github.mimorakun.rumblepiano.core.MidiSong;
import io.github.mimorakun.rumblepiano.core.Score;
import io.github.mimorakun.rumblepiano.core.VibrationPlan;

public final class MainActivity extends Activity {
    private static final int OPEN_MIDI = 1;
    private static final String[] OCTAVES = {"原音域（実験）", "1オクターブ下", "2オクターブ下", "3オクターブ下", "4オクターブ下"};
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable ticker = this::tick;
    private SharedPreferences prefs;
    private Motor motor;
    private Player player;
    private MidiSong midi, playing;
    private List<MidiSong.Line> playingLine;
    private double playingSpeed = 1;
    private final Set<Integer> chosenParts = new HashSet<>();
    private boolean loading;

    private TextView status, now;
    private EditText editor;
    private Button play, pause, parts, open;
    private Spinner songs, octave;
    private Ui.Slider tempo, power, offset, duty;
    private LinearLayout pulseRow;
    private CheckBox sound;
    private ProgressBar progress;
    private KeyboardView keyboard;
    private int mode;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        prefs = getSharedPreferences("settings", MODE_PRIVATE);
        motor = new Motor(this);
        setVolumeControlStream(AudioManager.STREAM_MUSIC);
        build();
        textMode(Score.PRESETS[0]);
        status.setText(motor.describe());
        openFrom(getIntent());
    }

    @Override protected void onNewIntent(Intent intent) { super.onNewIntent(intent); openFrom(intent); }
    /** Android ends vibration for apps in the background, so stop the sound with it. */
    @Override protected void onPause() { stop(); super.onPause(); }

    // Layout

    private void build() {
        LinearLayout column = new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        int side = Ui.dp(this, 16);
        column.setPadding(side, Ui.dp(this, 10), side, Ui.dp(this, 10));

        add(column, Ui.text(this, "RUMBLE / PIANO", 26, 0xFFFFFFFF, true), 0);
        add(column, Ui.text(this, "スマホを、小さな楽器に。", 13, Ui.DIM, false), 0);
        status = Ui.text(this, "", 13, 0xFFFFFFFF, false);
        status.setLines(2); // keeps the controls still when the message changes
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        add(column, status, 8);

        songs = Ui.spinner(this, Score.TITLES, 0, i -> { if (i < Score.PRESETS.length) textMode(Score.PRESETS[i]); });
        open = Ui.button(this, "MIDIを開く", Ui.KEY, this::chooseMidi);
        add(column, Ui.row(this, 8, songs, 1, open, 1), 12);

        editor = new EditText(this);
        editor.setBackground(Ui.box(this, Ui.PANEL, 0));
        editor.setTextColor(0xFFFFFFFF);
        editor.setTextSize(15);
        editor.setMinLines(2); editor.setMaxLines(5);
        editor.setGravity(Gravity.TOP | Gravity.START);
        editor.setInputType(android.text.InputType.TYPE_CLASS_TEXT | android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE
                | android.text.InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        editor.setContentDescription("楽譜");
        int pad = Ui.dp(this, 10);
        editor.setPadding(pad, pad, pad, pad);
        add(column, editor, 8);
        parts = Ui.button(this, "振動させるパート", Ui.KEY, this::chooseParts);
        add(column, Ui.row(this, 8, parts, 1), 8);

        play = Ui.button(this, "▶  演奏", Ui.ACTIVE, this::play);
        pause = Ui.button(this, "一時停止", Ui.KEY, this::togglePause);
        add(column, Ui.row(this, 8, play, 1.4f, pause, 1, Ui.button(this, "■  停止", Ui.KEY, this::stop), 1), 8);
        progress = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
        progress.setMax(1000);
        progress.setProgressTintList(android.content.res.ColorStateList.valueOf(0xFF35B7A3));
        add(column, progress, 6);
        now = Ui.text(this, "—", 18, 0xFFFFFFFF, true);
        add(column, now, 2);

        tempo = new Ui.Slider(this, v -> stop());
        add(column, tempo, 8);
        power = new Ui.Slider(this, v -> { stop(); save("power", v); }).set("強さ", 0, 100, 5, prefs.getInt("power", 80), v -> v + "%");
        add(column, power, 4);
        offset = new Ui.Slider(this, v -> { stop(); save("offset", v); })
                .set("振動の遅延", -500, 500, 10, prefs.getInt("offset", 0), v -> (v > 0 ? "+" : "") + v + " ms（＋で振動を遅く）");
        add(column, offset, 4);
        sound = new CheckBox(this);
        sound.setText("音も鳴らす（全パート）"); sound.setTextColor(0xFFFFFFFF); sound.setTextSize(14);
        sound.setChecked(prefs.getBoolean("sound", true));
        sound.setOnCheckedChangeListener((b, on) -> { stop(); prefs.edit().putBoolean("sound", on).apply(); });
        add(column, sound, 0);

        String[] modes = motor.hasFrequency()
                ? new String[]{"連続（リズムと強弱）", "パルス変調（音程・実験）", "周波数指定（音程・実験）"}
                : new String[]{"連続（リズムと強弱）", "パルス変調（音程・実験）"};
        mode = Math.min(prefs.getInt("mode", VibrationPlan.CONTINUOUS), modes.length - 1);
        Spinner modeBox = Ui.spinner(this, modes, mode, i -> { stop(); mode = i; save("mode", i); showMode(); });
        add(column, Ui.row(this, 8, Ui.text(this, "振動方式", 14, 0xFFFFFFFF, false), 0, modeBox, 1), 8);

        pulseRow = new LinearLayout(this);
        pulseRow.setOrientation(LinearLayout.VERTICAL);
        octave = Ui.spinner(this, OCTAVES, prefs.getInt("octave", 2), i -> { stop(); save("octave", i); });
        add(pulseRow, Ui.row(this, 8, Ui.text(this, "音域", 14, 0xFFFFFFFF, false), 0, octave, 1), 8);
        duty = new Ui.Slider(this, v -> { stop(); save("duty", v); }).set("ON比率", 10, 90, 5, prefs.getInt("duty", 50), v -> v + "%");
        add(pulseRow, duty, 8);
        add(column, pulseRow, 0);
        add(column, Ui.row(this, 8, Ui.button(this, "モーターの確認（2秒）", Ui.KEY, this::testMotor), 1), 8);
        add(column, Ui.text(this, "モーターは1つなので、重なった音は一番高い音で振動します。実際の音程や強さは機種によって変わります。"
                + "振動しないときは、端末の振動設定と省電力モードを確認してください。", 12, Ui.DIM, false), 10);

        ScrollView scroll = new ScrollView(this);
        scroll.addView(column);
        keyboard = new KeyboardView(this, this::manual);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(Ui.BACK);
        // Holding focus here keeps the on-screen keyboard closed until the score is tapped.
        root.setFocusableInTouchMode(true);
        root.addView(scroll, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1));
        LinearLayout.LayoutParams k = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, Ui.dp(this, 130));
        k.setMargins(Ui.dp(this, 6), Ui.dp(this, 6), Ui.dp(this, 6), Ui.dp(this, 8));
        root.addView(keyboard, k);
        root.setOnApplyWindowInsetsListener((v, insets) -> {
            if (Build.VERSION.SDK_INT >= 30) {
                Insets i = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
                v.setPadding(i.left, i.top, i.right, i.bottom);
                keyboard.setVisibility(insets.isVisible(WindowInsets.Type.ime()) ? View.GONE : View.VISIBLE);
            } else {
                v.setPadding(insets.getSystemWindowInsetLeft(), insets.getSystemWindowInsetTop(), insets.getSystemWindowInsetRight(), insets.getSystemWindowInsetBottom());
            }
            return insets;
        });
        setContentView(root);
        root.requestFocus();
        pause.setEnabled(false);
        showMode();
    }

    private void add(LinearLayout parent, View v, int topDp) {
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        p.topMargin = Ui.dp(this, topDp);
        parent.addView(v, p);
    }

    private void showMode() { pulseRow.setVisibility(mode == VibrationPlan.PULSE ? View.VISIBLE : View.GONE); }
    private void save(String key, int value) { prefs.edit().putInt(key, value).apply(); }

    // Songs

    private void textMode(String text) {
        stop();
        midi = null;
        editor.setText(text);
        editor.setEnabled(true);
        parts.setVisibility(View.GONE);
        tempo.set("テンポ", 30, 240, 5, 100, v -> v + " BPM");
    }

    private void chooseMidi() {
        if (loading) return;
        stop();
        // Many file apps do not know the MIDI type, so accept everything and check the contents.
        startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"), OPEN_MIDI);
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request == OPEN_MIDI && result == RESULT_OK && data != null && data.getData() != null) load(data.getData());
    }

    private void openFrom(Intent intent) {
        if (intent != null && Intent.ACTION_VIEW.equals(intent.getAction()) && intent.getData() != null) load(intent.getData());
    }

    private void load(Uri uri) {
        stop();
        loading = true;
        open.setEnabled(false); play.setEnabled(false); songs.setEnabled(false);
        status.setText("MIDIを読み込んでいます…");
        new Thread(() -> {
            MidiSong song = null;
            String name = "MIDI", error = null;
            try {
                name = nameOf(uri);
                song = MidiSong.parse(read(uri));
            } catch (MidiSong.FormatException e) { error = e.getMessage();
            } catch (IOException | RuntimeException e) { error = "ファイルを開けません: " + e.getMessage(); }
            MidiSong loaded = song; String title = name, message = error;
            handler.post(() -> {
                loading = false;
                open.setEnabled(true); play.setEnabled(true); songs.setEnabled(true);
                status.setText(motor.describe());
                if (isDestroyed()) return;
                if (loaded == null) alert("MIDIを読み込めません", message); else showMidi(loaded, title);
            });
        }, "MIDI loader").start();
    }

    private byte[] read(Uri uri) throws IOException {
        try (InputStream in = getContentResolver().openInputStream(uri)) {
            if (in == null) throw new IOException("空のファイルです。");
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buffer = new byte[65536];
            for (int n; (n = in.read(buffer)) > 0; ) {
                out.write(buffer, 0, n);
                if (out.size() > 16 * 1024 * 1024) throw new IOException("MIDIは16MB以内にしてください。");
            }
            return out.toByteArray();
        }
    }

    private String nameOf(Uri uri) {
        try (Cursor c = getContentResolver().query(uri, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (c != null && c.moveToFirst() && c.getString(0) != null) return c.getString(0);
        } catch (RuntimeException ignored) { }
        return uri.getLastPathSegment() == null ? "MIDI" : uri.getLastPathSegment();
    }

    private void showMidi(MidiSong song, String name) {
        stop();
        midi = song;
        chosenParts.clear();
        for (MidiSong.Part p : song.parts) if (!p.isDrum()) chosenParts.add(p.key());
        if (chosenParts.isEmpty()) for (MidiSong.Part p : song.parts) chosenParts.add(p.key());
        editor.setText(String.format(Locale.JAPAN, "%s\n%.1f秒 · %dパート", name, song.duration, song.parts.size()));
        editor.setEnabled(false);
        parts.setVisibility(View.VISIBLE);
        showParts();
        tempo.set("再生速度", 25, 200, 5, 100, v -> v + "%");
    }

    private void showParts() { parts.setText("振動させるパート（" + chosenParts.size() + " / " + midi.parts.size() + "）"); }

    private void chooseParts() {
        stop();
        MidiSong song = midi;
        if (song == null) return;
        String[] names = new String[song.parts.size()];
        boolean[] on = new boolean[names.length];
        for (int i = 0; i < names.length; i++) { names[i] = song.parts.get(i).name; on[i] = chosenParts.contains(song.parts.get(i).key()); }
        new AlertDialog.Builder(this).setTitle("振動させるパート")
                .setMultiChoiceItems(names, on, (d, i, checked) -> on[i] = checked)
                .setNegativeButton("取消", null)
                .setPositiveButton("適用", (d, w) -> {
                    chosenParts.clear();
                    for (int i = 0; i < on.length; i++) if (on[i]) chosenParts.add(song.parts.get(i).key());
                    showParts();
                }).show();
    }

    // Playback

    private VibrationPlan.Settings settings(double speed, boolean pitchAsStrength) {
        VibrationPlan.Settings s = new VibrationPlan.Settings();
        s.mode = mode;
        s.power = power.value() / 100.0;
        s.duty = duty.value() / 100.0;
        s.octavesDown = octave.getSelectedItemPosition();
        s.speed = speed;
        s.pitchAsStrength = pitchAsStrength;
        if (motor.hasFrequency()) { s.minHz = motor.minHz; s.maxHz = motor.maxHz; }
        return s;
    }

    private void play() {
        if (loading) return;
        closeInput();
        stop();
        try {
            MidiSong song = midi != null ? midi : Score.parse(editor.getText().toString());
            double speed = midi != null ? tempo.value() / 100.0 : tempo.value() / 60.0;
            List<MidiSong.Line> line = song.highestLine(midi != null ? chosenParts : null);
            VibrationPlan plan = VibrationPlan.build(line, settings(speed, midi == null));
            Player p = new Player(this, motor, song, plan, speed, offset.value(), sound.isChecked());
            player = p; playing = song; playingLine = line; playingSpeed = speed;
            p.start();
            play.setText("演奏中…");
            pause.setEnabled(true);
            if (!motor.available) status.setText(motor.describe());
            else if (plan.chunks.isEmpty()) status.setText("振動させる音がありません。パートと強さを確認してください");
            else status.setText(sound.isChecked() ? "音と振動を同期再生中" : "振動のみ再生中");
            getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
            handler.post(ticker);
        } catch (MidiSong.FormatException e) { alert("楽譜を確認してください", e.getMessage());
        } catch (IOException e) { stop(); alert("再生できません", e.getMessage()); }
    }

    private void togglePause() {
        if (player == null) return;
        player.togglePause();
        pause.setText(player.isPaused() ? "再開" : "一時停止");
        play.setText(player.isPaused() ? "一時停止中" : "演奏中…");
        handler.removeCallbacks(ticker);
        handler.post(ticker);
    }

    private void stop() {
        handler.removeCallbacks(ticker);
        if (player != null) { player.stop(); player = null; status.setText(motor.describe()); }
        else motor.stop();
        getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        if (keyboard == null) return;
        play.setText("▶  演奏");
        pause.setText("一時停止"); pause.setEnabled(false);
        progress.setProgress(0);
        now.setText("—");
        keyboard.light(-1);
    }

    private void tick() {
        Player p = player;
        if (p == null) return;
        if (p.isComplete()) {
            String error = p.error();
            stop();
            if (!error.isEmpty()) alert("再生を停止しました", error);
            return;
        }
        double ms = p.positionMs(), t = ms / 1000 * playingSpeed;
        int pitch = -1;
        for (int lo = 0, hi = playingLine.size() - 1; lo <= hi; ) {
            int mid = (lo + hi) / 2;
            MidiSong.Line n = playingLine.get(mid);
            if (t < n.start) hi = mid - 1; else if (t >= n.end) lo = mid + 1; else { pitch = n.tone.pitch; break; }
        }
        keyboard.light(pitch < 0 ? -1 : pitch == 72 ? 72 : 60 + pitch % 12);
        now.setText(String.format(Locale.JAPAN, "%.1f / %.1f秒   %s", ms / 1000, p.durationMs() / 1000, pitch < 0 ? "休符" : MidiSong.noteName(pitch)));
        progress.setProgress((int) (1000 * ms / p.durationMs()));
        if (!p.isPaused()) handler.postDelayed(ticker, 30);
    }

    /** pitch -1 means the finger was lifted. */
    private void manual(int pitch) {
        if (player != null) stop();
        keyboard.light(pitch);
        if (pitch < 0) { motor.stop(); now.setText("—"); return; }
        closeInput();
        MidiSong song = new MidiSong();
        song.tones.add(new MidiSong.Tone(0, 0, 0, 8, pitch, 127));
        VibrationPlan plan = VibrationPlan.build(song.highestLine(null), settings(1, true));
        if (!plan.chunks.isEmpty()) motor.play(plan.chunks.get(0));
        now.setText(MidiSong.noteName(pitch));
    }

    private void testMotor() {
        stop();
        MidiSong song = new MidiSong();
        for (int i = 0; i < 10; i++) song.tones.add(new MidiSong.Tone(0, 0, i * .2, i * .2 + .1, 60, 127));
        VibrationPlan.Settings s = settings(1, false);
        s.mode = VibrationPlan.CONTINUOUS;
        VibrationPlan plan = VibrationPlan.build(song.highestLine(null), s);
        if (!plan.chunks.isEmpty()) motor.play(plan.chunks.get(0));
        status.setText(motor.available ? "0.1秒ON / 0.1秒OFF を10回" : motor.describe());
    }

    private void closeInput() {
        View focus = getCurrentFocus();
        if (focus != editor) return;
        editor.clearFocus();
        getSystemService(InputMethodManager.class).hideSoftInputFromWindow(editor.getWindowToken(), 0);
    }

    private void alert(String title, String message) {
        new AlertDialog.Builder(this).setTitle(title).setMessage(message).setPositiveButton("OK", null).show();
    }
}
