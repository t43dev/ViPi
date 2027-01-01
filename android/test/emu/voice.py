"""Voice typing checks: voice.py <vi.wav> <vi2.wav> <zh.wav>, 16 kHz mono 16 bit, one sentence each. Debug build."""
import os
import sys
import time

import harness as h

h.SERIAL = os.environ.get("ANDROID_SERIAL")
TEXT = 131073
PKG = "dev.t43.vipi"


def clip(path):
    if path:
        h.adb("push", path, "/data/local/tmp/clip.wav")
        h.sh(f"run-as {PKG} cp /data/local/tmp/clip.wav files/clip.wav")
    h.sh(f"am broadcast -a {PKG}.DUMP -p {PKG} --es id clip --es voiceClip '{'/data/data/' + PKG + '/files/clip.wav' if path else ''}' >/dev/null")


def seconds(path):
    return (os.path.getsize(path) - 44) / 32000


def state():
    h.refresh()
    return h.VOICE


def speak(path, upto=None):
    clip(path)
    h.tap("right")
    time.sleep(upto or seconds(path) + 1.5)


def done():
    h.tap("right")
    for _ in range(20):
        time.sleep(0.3)
        if state() == "IDLE":
            return h.field()
    return "still " + h.VOICE


def words(text):
    return text.split("|")[0]


def check(name, good, got):
    print("PASS" if good else "FAIL", name, "|", got, flush=True)
    h.RESULTS.append(good)


vi, vi2, zh = sys.argv[1:4]
only = sys.argv[4] if len(sys.argv) > 4 else ""   # "end": only the checks after the Chinese ones
h.sh(f"pm grant {PKG} android.permission.RECORD_AUDIO")
h.set_field(TEXT)
h.clear()
h.refresh()
if h.mode() == "CHINESE":
    h.tap("mode")

if only != "end":
    speak(vi)
    first = words(done())
    check("a sentence", len(first.split()) > 5 and first.endswith("."), first)

    h.tap("backspace", "backspace", "backspace")
    cut = words(h.field())
    speak(vi2)
    both = words(done())
    check("goes on mid-sentence", both.startswith(cut + " ") and both[len(cut) + 1].islower(), both[len(cut) - 5:])

    h.clear()
    h.tap("backspace")
    speak(vi, 4)
    live = words(h.field())
    h.tap("a")
    time.sleep(2)
    after = words(h.field())
    check("a key stops it and keeps the text", state() == "IDLE" and len(after) > 5 and after.endswith("a"), f"{live} -> {after}")

    h.clear()
    h.tap("backspace")
    speak(vi, 4)
    h.sh("input keyevent KEYCODE_HOME")
    time.sleep(2)
    h.sh(f"am start -f 0x20000000 -n {PKG}/.SettingsActivity >/dev/null")
    time.sleep(2)
    h.sh("input tap 540 860")
    time.sleep(1.5)
    kept = words(h.field())
    check("leaving the app stops it and keeps the text", state() == "IDLE" and len(kept) > 5, kept)

    h.set_field(0x1, 3)
    h.clear()
    h.tap("backspace")
    speak(vi)
    search = words(done())
    check("no closing full stop in a search field", len(search) > 20 and not search.endswith("."), search)

    h.set_field(0x81, 6)
    h.refresh()
    h.tap("right")
    time.sleep(1)
    check("no microphone in a password field", state() == "IDLE", h.VOICE)

    h.set_field(TEXT)
    h.clear()
    h.tap("backspace")
    h.tap("mode")
    speak(zh)
    chinese = words(done())
    check("Chinese", any("\u4e00" <= c <= "\u9fff" for c in chinese), chinese)
    h.clear()
    h.tap("backspace")
    speak(zh, 3)
    h.tap("mode")
    time.sleep(1)
    check("changing the language stops it", state() == "IDLE" and h.mode() != "CHINESE", h.mode())

h.clear()
h.tap("backspace")
with open("/tmp/vipi-silence.wav", "wb") as f:
    f.write(bytes(44))
clip("/tmp/vipi-silence.wav")
os.remove("/tmp/vipi-silence.wav")
h.tap("right")
time.sleep(28)
early = state()
time.sleep(5)
check("30 s of silence stop it", early == "LISTENING" and state() == "IDLE" and words(h.field()) == "", h.field())

clip(None)
h.tap("right")
time.sleep(2)
real = state()
h.tap("right")
time.sleep(1.5)
check("the microphone opens", real == "LISTENING" and state() == "IDLE", real)

h.sh(f"am broadcast -a {PKG}.DUMP -p {PKG} --es id set --es set voiceTyping=false >/dev/null")
h.tap("right")
time.sleep(1)
check("switched off: no microphone", state() == "IDLE", h.VOICE)
h.sh(f"am broadcast -a {PKG}.DUMP -p {PKG} --es id set --es set voiceTyping=true >/dev/null")
print(f"{sum(h.RESULTS)}/{len(h.RESULTS)}")
