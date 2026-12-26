"""Drives the app on an emulator: plays a MIDI file and checks that vibration reached the system."""
import re, subprocess, sys, time
import xml.etree.ElementTree as ET
PKG = "io.github.mimorakun.rumblepiano"

def adb(*a, binary=False):
    r = subprocess.run(["adb", *a], capture_output=True, timeout=120)
    return r.stdout if binary else r.stdout.decode("utf-8", "replace") + r.stderr.decode("utf-8", "replace")

def nodes():
    for _ in range(5):
        adb("shell", "rm", "-f", "/sdcard/ui.xml")
        adb("shell", "uiautomator", "dump", "/sdcard/ui.xml")
        text = adb("exec-out", "cat", "/sdcard/ui.xml")
        if "<hierarchy" in text:
            return list(ET.fromstring(text[text.index("<hierarchy"):].encode()).iter("node"))
        time.sleep(1)
    sys.exit("FAIL  uiautomator")

def find(label):
    all = nodes()
    for n in all:
        if n.get("text", "") == label: return n
    for n in all:
        if label in n.get("text", "") or label in n.get("content-desc", ""):
            return n
    return None

def tap(label):
    n = find(label)
    if n is None: sys.exit("FAIL  not found: " + label)
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", n.get("bounds")))
    adb("shell", "input", "tap", str((x1 + x2) // 2), str((y1 + y2) // 2))

def shot(name):
    open(f"shots/{name}.png", "wb").write(adb("exec-out", "screencap", "-p", binary=True))

def vibrations():
    out = adb("shell", "dumpsys", "vibrator_manager")
    if "find service" in out: out = adb("shell", "dumpsys", "vibrator")
    return [l.strip() for l in out.splitlines() if PKG in l]

def alive(step):
    if not adb("shell", "pidof", PKG).strip():
        print(adb("logcat", "-d", "-s", "AndroidRuntime:E")); sys.exit("FAIL  crashed at " + step)
    print("PASS ", step)

print("INFO  Android", adb("shell", "getprop", "ro.build.version.release").strip())
adb("shell", "am", "start", "-W", "-n", PKG + "/.MainActivity"); time.sleep(3)
alive("起動"); shot("start")
n = find("モーター:")
print("INFO ", n.get("text") if n is not None else "motor status not found")
def where(label):
    n = find(label)
    if n is None: sys.exit("FAIL  not found: " + label)
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", n.get("bounds")))
    return str((x1 + x2) // 2), str((y1 + y2) // 2)

def touch(at): adb("shell", "input", "tap", *at)
def text(label):
    n = find(label)
    return n.get("text") if n is not None else None

# The screen never becomes idle while playing, so labels can only be read when paused or stopped.
PLAY, PAUSE, STOP = where("▶"), where("一時停止"), where("■")

def newest(count_before, step):
    v = vibrations()
    print("INFO  振動の記録:", len(v) - count_before)
    if len(v) <= count_before: shot("playing"); sys.exit("FAIL  no vibration recorded: " + step)
    print("INFO    ", v[-1][:420])
    alive(step)

before = len(vibrations())
touch(PLAY); time.sleep(2); touch(PAUSE); time.sleep(1.5); shot("paused")
a = text("秒   "); time.sleep(1); b = text("秒   ")
print("INFO  一時停止した位置:", a)
if text("再開") is None or a is None or a != b or a.startswith("0.0"):
    sys.exit(f"FAIL  pause: {a} {b}")
touch(PAUSE); time.sleep(1.5); touch(PAUSE); time.sleep(1.5)
c = text("秒   "); print("INFO  再開後の位置:", c)
if c is None or not 0.8 < float(c.split()[0]) - float(a.split()[0]) < 3: sys.exit("FAIL  resume")
touch(STOP); time.sleep(1); newest(before, "演奏・一時停止・再開")

adb("push", "MIDI-demo.mid", "/sdcard/Download/MIDI-demo.mid")
touch(where("MIDIを開く")); time.sleep(5); shot("picker")
if find("MIDI-demo") is None:
    touch(where("Show roots")); time.sleep(2); touch(where("Downloads")); time.sleep(3)
for attempt in range(4):  # older pickers react to a slower press on the thumbnail, not to the name
    if find("MIDI-demo.mid") is None: break
    x, y = where("MIDI-demo.mid")
    if attempt % 2: y = str(int(y) - 250)
    adb("shell", "input", "swipe", x, y, x, y, "90"); time.sleep(4)
    if find("▶") is not None: break
shot("midi")
loaded = find("振動させるパート（1 / 1）") is not None
if loaded:
    alive("MIDIファイルを開く")
elif find("MIDI-demo.mid") is not None:
    # Android 11's own file picker lists the file but ignores simulated taps.
    print("INFO  未確認: 標準のファイル選択画面が自動操作に反応しないため、MIDIを開く操作は省略")
    for _ in range(3):
        adb("shell", "input", "keyevent", "4"); time.sleep(2)
        if find("▶") is not None: break
else:
    sys.exit("FAIL  MIDI not loaded")
PLAY = where("▶")
LENGTH = 5 if loaded else 14
before = len(vibrations()); touch(PLAY); time.sleep(LENGTH)
if find("▶") is None: sys.exit("FAIL  did not stop at the end")
newest(before, ("MIDI" if loaded else "楽譜") + "の演奏と終了")

for mode in ["パルス変調", "周波数指定"]:
    touch(where("連続（" if mode == "パルス変調" else "パルス変調")); time.sleep(1.5)
    if find(mode) is None:
        print("INFO ", mode, "はこの端末では非対応"); adb("shell", "input", "keyevent", "4"); continue
    touch(where(mode)); time.sleep(1.5)
    before = len(vibrations()); touch(PLAY); time.sleep(LENGTH)
    if find("▶") is None: sys.exit("FAIL  " + mode + " did not stop")
    newest(before, mode + "の演奏")

x1, y1, x2, y2 = map(int, re.findall(r"\d+", find("鍵盤").get("bounds")))
before = len(vibrations())
adb("shell", "input", "swipe", str(x1 + 40), str(y2 - 40), str(x2 - 40), str(y2 - 40), "1500"); time.sleep(1)
newest(before, "鍵盤をなぞる")
