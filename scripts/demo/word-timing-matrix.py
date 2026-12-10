#!/usr/bin/env python3
"""Word-timing matrix probe: drive sd_voicegarden-spd directly for a set
of voices and report the mark-event stream quality for each —
mapping (right words, right order) and pacing (spread over the
utterance, not bunched at one end)."""
import os
import subprocess
import sys
import time
import re

MOD = os.path.expanduser("~/.local/libexec/speech-dispatcher-modules/sd_voicegarden-spd")
WORDS = "The quick brown fox jumps over the lazy dog".split()

parts = [f"<mark name=\"w{i}\"/>{w}" for i, w in enumerate(WORDS)]
ssml = "<speak>" + " ".join(parts) + "</speak>"


def probe(voice, label):
    p = subprocess.Popen([MOD], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.DEVNULL,
                         env=dict(os.environ, HOME=os.path.expanduser("~")))
    send = lambda line: (p.stdin.write(line.encode() + b"\n"), p.stdin.flush())

    def read_reply():
        line = p.stdout.readline().decode(errors="replace").rstrip()
        while len(line) > 3 and line[3] == "-":
            nxt = p.stdout.readline().decode(errors="replace").rstrip()
            line += "\n" + nxt
            if not (len(nxt) > 3 and nxt[3] == "-"):
                break
        return line

    send("INIT")
    read_reply()
    send("SET")
    p.stdin.write(f"rate=0\npitch=0\nvolume=0\nlanguage=en\nsynthesis_voice={voice}\n.\n".encode())
    p.stdin.flush()
    read_reply(); read_reply()

    send("SPEAK"); read_reply()
    t0 = time.time()
    p.stdin.write(ssml.encode() + b"\n.\n"); p.stdin.flush()

    audio_bytes = 0
    marks = []       # (t, word)
    begin = end = None
    mark_re = re.compile(r"^700-(\S+)$")
    while True:
        line = p.stdout.readline()
        if not line:
            break
        if line.startswith(b"705-"):
            if line.startswith(b"705-AUDIO"):
                audio_bytes += len(line) - len(b"705-AUDIO\x00") - 1
                p.stdout.readline()
            continue
        if line.startswith(b"705 "):
            continue
        s = line.decode(errors="replace").strip()
        if not s:
            continue
        t = time.time() - t0
        if s == "701 BEGIN":
            begin = t
        elif s == "702 END":
            end = t
            break
        elif s.startswith("301"):
            print(f"  {label:24} FAILED: {s}")
            end = t
            break
        else:
            m = mark_re.match(s)
            if m and not s.endswith("INDEX MARK"):
                idx = int(m.group(1)[1:])
                marks.append((t, WORDS[idx] if idx < len(WORDS) else m.group(1)))
    try:
        send("QUIT"); p.wait(timeout=5)
    except Exception:
        p.kill()

    if end is None:
        print(f"  {label:24} FAILED: no 702 END (audio {audio_bytes}B, {len(marks)} marks)")
        return
    got = [w for _, w in marks]
    spread = (marks[-1][0] - marks[0][0]) if len(marks) > 1 else 0
    gaps = [round(marks[i+1][0] - marks[i][0], 2) for i in range(len(marks) - 1)]
    ok_words = got == WORDS[:len(got)] and len(got) == len(WORDS)
    print(f"  {label:24} {'OK ' if ok_words else 'BAD'} words {len(got)}/{len(WORDS)}"
          f"  audio {audio_bytes//1000}kB  dur {end - (begin or 0):.1f}s"
          f"  mark-spread {spread:.2f}s  gaps {gaps[:8]}")


print(f"text: {' '.join(WORDS)}  ({len(WORDS)} marks)")
print("--- module level (no playback pacing: spread reflects synthesis+chunk pacing) ---")
for voice, label in [
    ("kokoro-en-v0_19#1", "kokoro (local)"),
    ("piper-en_US-amy-low#0", "piper (local, 16k)"),
    ("piper-en_GB-alan-medium-int8#0", "piper med (local)"),
    ("coqui-en-ljspeech#0", "coqui (local)"),
    ("edge/en-GB-MaisieNeural", "edge (cloud, WS)"),
    ("azure/en-GB-SoniaNeural", "azure (cloud, WS)"),
]:
    try:
        probe(voice, label)
    except Exception as e:
        print(f"  {label:24} ERROR: {e}")
