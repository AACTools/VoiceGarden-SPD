# Demo videos — SPD (Linux) platform

Short, repeatable terminal recordings for the voice-garden-website.
Everything here runs unattended with visible pacing, so a recording is
just "run the script in a terminal while capturing".

## What to record

| # | Scene | What it shows |
|---|-------|---------------|
| 1 | `demo.sh` scene 1 | `doctor` — install verified end-to-end |
| 2 | scene 2 | model find → install → `lexicon` → **audible speech** through `spd-say` |
| 3 | scene 3 | **cloning**: a 5 s clip becomes a voice in one command, then speaks |
| 4 | scene 4 | cloud: `engine add` (key hidden in an env var), voice search, Azure speaks |
| 5 | scene 5 | **word timing**: mark events arriving word-by-word over raw SSIP |
| 6 | (desktop, OBS) | a real app: Orca reading, or `spd-say` in a terminal — "every Linux TTS app" |

Scene 6 is a desktop capture (OBS), not terminal-only; scenes 1–5 are
one `demo.sh` run you can cut into clips.

## Recording

```bash
# in the repo, on a machine where speechd's audio works (see caveat):
export DEMO_AZURE_KEY=…        # optional; scene 4 shows $DEMO_AZURE_KEY, never the key
export DEMO_AZURE_REGION=uksouth
export DEMO_REFERENCE_WAV=~/clips/reference.wav   # 5–20 s of clean speech
./scripts/demo/demo.sh
```

Capture options:

- **asciinema** — `asciinema rec demo.cast`, run the script, then
  `agg demo.cast demo.gif` (or convert to mp4). Cleanest for terminal
  scenes; the audio doesn't embed, so record the machine's output
  separately or demo on-camera audio.
- **vhs** (charmbracelet) — write a `.tape` that runs `demo.sh`; renders
  mp4/gif deterministically. Good for re-records after changes.
- **OBS** — screen+audio capture of a terminal; the only option that
  captures the spoken audio in-file, and needed for scene 6.

Pacing knobs: `TYPE_DELAY=0.02` (per keystroke), `PAUSE=0.6` (after each
command). For a shorter video, lower both; for narration, raise them.

## Keeping the video snappy

Pre-seed before recording (downloads are the only slow part):

```bash
voicegarden-spd model install piper-en_US-amy-low   # 60 MB
voicegarden-spd model install kyutai-en-pocket-tts-int8  # 94 MB
voicegarden-spd lexicon install
voicegarden-spd clone create demo --model kyutai-en-pocket-tts-int8 \
    --reference "$DEMO_REFERENCE_WAV"               # demo.sh re-creates harmlessly
```

## Word-timing scene details

`word-timing.py` speaks one `<mark name="wN"/>`-tagged sentence and
prints each `700 INDEX MARK` event as it arrives — the exact event
stream Orca/Firefox use for word highlighting. Requirements: a running
speech-dispatcher with the module loaded (restart the daemon after
installing), and a daemon whose audio path actually plays (below).

## Audio caveat (found the hard way)

speechd's pulse backend can hang in `pa_drain` on **pipewire under
xrdp** (streams are accepted but never advance, jamming the daemon for
*any* module — espeak included). The module itself is unaffected: it
streams correctly at the module-protocol level and in CI. Record on a
local session (or CI-like pulse null-sink); if a demo run hangs in
scene 2, restart speechd and record the audio-bearing scenes on
hardware. Symptom check: `spd-say -o espeak-ng -w x` hanging means the
daemon's audio is jammed — not the module.
