"""Drives the app on an emulator: plays a MIDI file and checks that vibration reached the system."""
import re, subprocess, sys, time
import xml.etree.ElementTree as ET
PKG = "io.github.mimorakun.rumblepiano"

def adb(*a, binary=False):
    r = subprocess.run(["adb", *a], capture_output=True, timeout=120)
    return r.stdout if binary else r.stdout.decode("utf-8", "replace") + r.stderr.decode("utf-8", "replace")

def nodes():
    for _ in range(5):
        adb("shell", "uiautomator", "dump", "/sdcard/ui.xml")
        text = adb("exec-out", "cat", "/sdcard/ui.xml")
        if "<hierarchy" in text:
            return list(ET.fromstring(text[text.index("<hierarchy"):].encode()).iter("node"))
        time.sleep(1)
    sys.exit("FAIL  uiautomator")

def find(label):
    for n in nodes():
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
before = len(vibrations())
tap("演奏"); time.sleep(4); shot("playing"); alive("楽譜の演奏")
n = find("秒   "); print("INFO  再生位置:", n.get("text") if n is not None else "表示なし")
if n is None: sys.exit("FAIL  playback did not run")
tap("一時停止"); time.sleep(1)
if find("再開") is None: sys.exit("FAIL  pause")
a = find("秒   ").get("text"); time.sleep(1); b = find("秒   ").get("text")
if a != b: sys.exit(f"FAIL  position moved while paused: {a} {b}")
tap("再開"); time.sleep(1.5); alive("一時停止と再開")
if find("秒   ").get("text") == a: sys.exit("FAIL  resume")
tap("停止"); time.sleep(1)
v = vibrations()
print("INFO  振動の記録:", len(v) - before)
for l in v[-3:]: print("INFO    ", l[:600])
if len(v) <= before: sys.exit("FAIL  no vibration recorded")
alive("振動の送信")
adb("push", "MIDI-demo.mid", "/sdcard/Download/MIDI-demo.mid")
tap("MIDIを開く"); time.sleep(4)
if find("MIDI-demo") is None:
    tap("Show roots"); time.sleep(2); tap("Downloads"); time.sleep(2)
shot("picker"); tap("MIDI-demo"); time.sleep(3); shot("midi"); alive("MIDIファイルを開く")
if find("振動させるパート（1 / 1）") is None: sys.exit("FAIL  MIDI not loaded")
before = len(vibrations())
tap("演奏"); time.sleep(4); alive("MIDIの演奏")
if len(vibrations()) <= before: sys.exit("FAIL  MIDI vibration")
if find("▶") is None: sys.exit("FAIL  did not finish")
print("PASS  曲の終わりで停止")
errors = [l for l in adb("logcat", "-d").splitlines() if "MediaPlayer" in l and " E " in l]
for l in errors[-5:]: print("INFO  音声:", l)
