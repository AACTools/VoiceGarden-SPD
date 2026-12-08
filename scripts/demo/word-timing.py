#!/usr/bin/env python3
"""SSIP word-timing demo: speak a sentence with per-word <mark> tags and
print each INDEX MARK event as it arrives — the timing every speechd
client (Orca, Firefox, any libspeechd app) receives.

Usage:
  python3 scripts/demo/word-timing.py [voice] [sentence]

Requires a running speech-dispatcher with the voicegarden-spd module
(restart the daemon after installing). Raw SSIP over the session socket
— no client library needed, so the wire format is visible.
"""
import os
import socket
import sys
import time

SOCK = os.environ.get(
    "SPEECHD_SOCKET", "/run/user/%u/speech-dispatcher/speechd.sock" % os.getuid()
)
VOICE = sys.argv[1] if len(sys.argv) > 1 else "kokoro-en-v0_19#1"
WORDS = (sys.argv[2] if len(sys.argv) > 2 else "Every word here gets its own mark").split()

# One <mark> per word: speechd passes them through, the module times
# each against the synthesised audio, and the daemon reports each
# 700 INDEX MARK event back to us as the word is spoken.
parts = []
for i, w in enumerate(WORDS):
    parts.append(f"<mark name=\"w{i}\"/>{w}")
ssml = "<speak>" + " ".join(parts) + "</speak>"

sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
sock.connect(SOCK)


def cmd(c, expect_reply=True):
    sock.sendall((c + "\r\n").encode())
    if not expect_reply:
        return ""
    sock.settimeout(5)
    data = sock.recv(4096).decode(errors="replace").strip()
    return data


def check(label, c, want="2"):
    reply = cmd(c)
    ok = reply.split(" ", 1)[0].startswith(want)
    print(f"  {label:<10} {c}" + (f"   ok: {reply.splitlines()[-1]}" if ok else f"  FAIL: {reply}"))
    if not ok:
        sys.exit(f"SSIP command rejected: {c}")
    return reply


print(f"voice: {VOICE}")
print(f"text : {' '.join(WORDS)}\n")

check("module", "SET self OUTPUT_MODULE voicegarden-spd")
check("voice", f"SET self SYNTHESIS_VOICE {VOICE}")
check("ssml", "SET self SSML_MODE on")
check("notify", "SET self NOTIFICATION all on")

print("\n--- speaking (events as they arrive) ---")
cmd("SPEAK")
sock.sendall((ssml + "\r\n.\r\n").encode())
sock.settimeout(5)
print(sock.recv(4096).decode(errors="replace").strip().splitlines()[-1])

sock.settimeout(30)
t0 = time.time()
mark_re = None
import re
try:
    while True:
        b = sock.recv(4096)
        if not b:
            print("  (daemon closed the connection)")
            break
        for line in b.decode(errors="replace").split("\r\n"):
            line = line.strip()
            if not line:
                continue
            dt = time.time() - t0
            if line.startswith("701"):
                print(f"{dt:6.2f}s  BEGIN")
            elif line.startswith("700-") or line.startswith("700 "):
                # 700-<id>, 700-<uid>, 700-<mark name>, 700 INDEX MARK
                if mark_re is None:
                    mark_re = re.compile(r"700-(\S+)$")
                m = mark_re.search(line)
                if m and not line.endswith("INDEX MARK"):
                    word_idx = int(m.group(1)[1:])
                    word = WORDS[word_idx] if word_idx < len(WORDS) else m.group(1)
                    print(f"{dt:6.2f}s  ▸ {word}")
            elif line.startswith("702"):
                print(f"{dt:6.2f}s  END")
                sys.exit(0)
            elif line.startswith("70"):
                print(f"{dt:6.2f}s  {line}")
except socket.timeout:
    print("  (timed out waiting for events)")
