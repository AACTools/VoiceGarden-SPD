#!/usr/bin/env python3
"""End-to-end word-timing verification for the AAC/reading use case.

Speaks one <mark>-tagged sentence through speech-dispatcher as a real
SSIP client (notifications on), while capturing the audio that actually
plays. Reports, per word: when the client received the mark vs when
that word's audio was being played — the highlight-lag an AAC user
would see.

Requires the private alsa-routed daemon (scripts/demo/record.sh setup).
"""
import os
import socket
import subprocess
import sys
import time
import wave
import array

SOCK = os.environ.get("SPEECHD_SOCKET", "/tmp/opencode/vg.sock")
CAP = "/tmp/opencode/wt-e2e.wav"
VOICE = sys.argv[1] if len(sys.argv) > 1 else "kokoro-en-v0_19#1"
WORDS = (sys.argv[2] if len(sys.argv) > 2 else "The quick brown fox jumps over the lazy dog").split()

parts = [f"<mark name=\"w{i}\"/>{w}" for i, w in enumerate(WORDS)]
ssml = "<speak>" + " ".join(parts) + "</speak>"

# audio capture of what actually plays
if os.path.exists(CAP):
    os.unlink(CAP)
cap = subprocess.Popen(
    ["ffmpeg", "-loglevel", "error", "-f", "pulse", "-i", "vg-demo-null.monitor", "-y", CAP],
    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
time.sleep(1)
cap_t0 = time.time()

sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
sock.connect(SOCK)


def cmd(c, want="2"):
    sock.sendall((c + "\r\n").encode())
    sock.settimeout(5)
    data = sock.recv(4096).decode(errors="replace").strip()
    if not data.split(" ", 1)[0].startswith(want):
        sys.exit(f"SSIP rejected {c!r}: {data}")
    return data


print(f"voice: {VOICE}")
print(f"text : {' '.join(WORDS)}\n")
cmd("SET self OUTPUT_MODULE voicegarden-spd")
cmd(f"SET self SYNTHESIS_VOICE {VOICE}")
cmd("SET self SSML_MODE on")
cmd("SET self NOTIFICATION all on")

sock.sendall(b"SPEAK\r\n")
sock.settimeout(5)
sock.recv(4096)
sock.sendall(ssml.encode() + b"\r\n.\r\n")
sock.settimeout(5)
sock.recv(4096)

sock.settimeout(60)
t0 = time.time()
marks = []      # (wall_time, word)
begin = end = None
import re
mark_re = re.compile(r"^700-(\S+)$", re.M)
try:
    while True:
        b = sock.recv(4096)
        if not b:
            break
        for line in b.decode(errors="replace").split("\r\n"):
            line = line.strip()
            if not line:
                continue
            t = time.time() - t0
            if line.startswith("701"):
                begin = t
            elif line.startswith("702"):
                end = t
                raise SystemExit(0)
            else:
                m = mark_re.match(line)
                if m and m.group(1).startswith("w") and m.group(1)[1:].isdigit():
                    idx = int(m.group(1)[1:])
                    marks.append((t, WORDS[idx] if idx < len(WORDS) else m.group(1)))
except (socket.timeout, SystemExit):
    pass
finally:
    cap.terminate()
    cap.wait()
    end = end if end is not None else time.time() - t0

# audio analysis: when did each word's audio actually play?
w = wave.open(CAP)
a = array.array("h")
a.frombytes(w.readframes(w.getnframes()))
rate = w.getframerate()
nch = w.getnchannels()
dur = w.getnframes() / rate


def loud_second(s):
    seg = a[s * rate * nch:(s + 1) * rate * nch]
    return max((abs(x) for x in seg), default=0)


# audio timeline: mark each second with peak; find speech onset/offset
onset = next((s for s in range(int(dur)) if loud_second(s) > 2000), None)
speech_secs = [s for s in range(int(dur)) if loud_second(s) > 2000]
print(f"--- client events ---")
print(f"BEGIN {begin and round(begin,2)}s   END {end and round(end,2)}s   ({len(marks)} marks)")
if marks:
    spread = marks[-1][0] - marks[0][0]
    print(f"mark spread: {spread:.2f}s over a {speech_secs and (speech_secs[-1]-speech_secs[0]+1) or 0}s playback")
print(f"--- audio (captured {dur:.1f}s, speech {onset}..{speech_secs[-1] if speech_secs else '?'}s) ---")
half = (len(marks) + 1) // 2 if marks else 1
for t, word in marks:
    audio_pos = t - (onset or 0)
    print(f"  {t:6.2f}s  ▸ {word:<8} (audio at {audio_pos:+.2f}s rel. speech onset)"
          + ("  ← ON TIME" if -0.4 <= audio_pos <= 1.6 else "  ← leads/lags playback"))
