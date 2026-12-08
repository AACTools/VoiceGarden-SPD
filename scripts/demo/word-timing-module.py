#!/usr/bin/env python3
"""Module-level word-timing demo: drive sd_voicegarden-spd directly and
print each mark event as it arrives.

This is the same event stream the daemon relays to SSIP clients (Orca,
Firefox): one INDEX MARK per <mark> tag, timed against the synthesised
audio. Talking to the module directly keeps the demo independent of the
speechd audio backend (pipewire-pulse drain quirk — see README).
"""
import os
import re
import subprocess
import sys
import time

MOD = os.environ.get(
    "VGSPD_MODULE",
    os.path.expanduser("~/.local/libexec/speech-dispatcher-modules/sd_voicegarden-spd"),
)
VOICE = sys.argv[1] if len(sys.argv) > 1 else "kokoro-en-v0_19#1"
WORDS = (sys.argv[2] if len(sys.argv) > 2 else "Voice Garden speaks every word on time").split()

parts = []
for i, w in enumerate(WORDS):
    parts.append(f"<mark name=\"w{i}\"/>{w}")
ssml = "<speak>" + " ".join(parts) + "</speak>"

print(f"module : {os.path.basename(MOD)}")
print(f"voice  : {VOICE}")
print(f"text   : {' '.join(WORDS)}\n")

p = subprocess.Popen(
    [MOD],
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    stderr=subprocess.DEVNULL,
    env=dict(os.environ, HOME=os.path.expanduser("~")),
)


def send(line):
    p.stdin.write(line.encode() + b"\n")
    p.stdin.flush()


def read_reply():
    line = p.stdout.readline().decode(errors="replace").rstrip()
    while len(line) > 3 and line[3] == "-":
        nxt = p.stdout.readline().decode(errors="replace").rstrip()
        line += "\n" + nxt
        if not (len(nxt) > 3 and nxt[3] == "-"):
            break
    return line


send("INIT")
print("init   :", read_reply(), flush=True)
send("SET")
p.stdin.write(
    f"rate=0\npitch=0\nvolume=0\nlanguage=en\nsynthesis_voice={VOICE}\n.\n".encode()
)
p.stdin.flush()
print("set    :", read_reply(), flush=True)
print("set    :", read_reply(), flush=True)

send("SPEAK")
print("speak  :", read_reply(), flush=True)
print("--- events as they arrive ---", flush=True)

t0 = time.time()
p.stdin.write(ssml.encode() + b"\n.\n")
p.stdin.flush()

mark_re = re.compile(r"^700-(\S+)$")
try:
    while True:
        line = p.stdout.readline()
        if not line:
            print("(module closed)")
            break
        if line.startswith(b"705-"):
            if line.startswith(b"705-AUDIO"):
                p.stdout.readline()  # trailing "705 AUDIO"
            continue  # audio frames — not shown
        s = line.decode(errors="replace").strip()
        if not s:
            continue
        dt = time.time() - t0
        m = mark_re.match(s)
        if m and not s.endswith("INDEX MARK"):
            idx = int(m.group(1)[1:])
            word = WORDS[idx] if idx < len(WORDS) else m.group(1)
            print(f"{dt:6.2f}s  ▸ {word}", flush=True)
        elif s.startswith(("701", "702", "202", "200", "3")):
            print(f"{dt:6.2f}s  {s}", flush=True)
        if s.startswith(("702", "301")):
            break
finally:
    send("QUIT")
    try:
        p.wait(timeout=5)
    except subprocess.TimeoutExpired:
        p.kill()
