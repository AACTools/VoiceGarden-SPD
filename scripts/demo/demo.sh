#!/usr/bin/env bash
# demo.sh — paced, self-running VoiceGarden-SPD demo for recording.
#
# Each command is "typed" visibly, then executed. Record with
# asciinema/OBS/vhs (see README.md). Run it in a terminal sized 100x30+.
#
# Safety: cloud keys are never displayed — the azure step reads
# $DEMO_AZURE_KEY / $DEMO_AZURE_REGION from the environment, so the
# recording only ever shows the variable name. Set them before
# recording:
#   export DEMO_AZURE_KEY=... DEMO_AZURE_REGION=uksouth
# (unset → the cloud scene is skipped, not failed)
#
# Scenes can be pre-seeded to keep the video snappy — see README.md.

set -u
VG=${VGSPD_BIN:-voicegarden-spd}

TYPE_DELAY=${TYPE_DELAY:-0.02}   # seconds per character when "typing"
PAUSE=${PAUSE:-0.6}              # seconds after each command
SCENE=${SCENE:-all}              # SCENE=2 records only scene 2

want() { [ "$SCENE" = "all" ] || [ "$SCENE" = "$1" ]; }

hr()    { printf '\n\033[1;36m── %s ──\033[0m\n' "$*"; }
pause() { sleep "$PAUSE"; }
say()   { printf '\033[1;33m# %s\033[0m\n' "$*"; pause; }

type_run() {  # type_run "command line"  — types it, runs it
    local line="$*"
    printf '\033[1;32m$\033[0m '
    local i
    for ((i = 0; i < ${#line}; i++)); do
        printf '%s' "${line:i:1}"
        sleep "$TYPE_DELAY"
    done
    printf '\n'
    pause
    eval "$line"
    pause
}

type_run_speak() {  # speaking commands: hold while the audio plays
    local line="$*"
    printf '\033[1;32m$\033[0m '
    local i
    for ((i = 0; i < ${#line}; i++)); do
        printf '%s' "${line:i:1}"
        sleep "$TYPE_DELAY"
    done
    printf '\n'
    pause
    eval "$line"
    printf '\033[1;33m# (speaking…)\033[0m\n'
    sleep "${SPEAK_HOLD:-10}"
}

hr "1 · install check + voice inventory"
want 1 && type_run "$VG status"
want 1 && say "troubleshooting: voicegarden-spd doctor checks every model"

hr "2 · a local voice, from nothing"
want 2 && type_run "$VG model find piper-en_US-amy-low | head -3"
want 2 && say "install it — a 60 MB download, once"
want 2 && type_run "$VG model install piper-en_US-amy-low | tail -3"
want 2 && say "sherpa-onnx 2.x phonemizes through voicegarden lexicon bundles"
want 2 && type_run "$VG lexicon list"
want 2 && type_run_speak "spd-say -r -20 -o voicegarden-spd -y piper-en_US-amy-low#0 'Hello from VoiceGarden.'"

hr "3 · clone a voice from a 5-second clip"
want 3 && say "pocket: English, no transcript needed"
want 3 && type_run "$VG clone list || true"
want 3 && type_run "$VG clone create demo --model kyutai-en-pocket-tts-int8 --reference \"\$DEMO_REFERENCE_WAV\""
want 3 && type_run "$VG clone list"
want 3 && type_run_speak "spd-say -r -20 -o voicegarden-spd -y clone-demo#0 'This is my cloned voice.'"

hr "4 · cloud voices — key stays in the environment"
if want 4; then
    if [ -z "${DEMO_AZURE_KEY:-}" ]; then
        say "DEMO_AZURE_KEY not set — showing the engine catalogue instead"
        type_run "$VG engine list | head -8"
    else
        say "the key is typed as \$DEMO_AZURE_KEY — never shown"
        type_run "$VG engine add azure --set \"subscriptionKey=\$DEMO_AZURE_KEY\" --set \"region=\$DEMO_AZURE_REGION\" | tail -2"
        type_run "$VG voice search --engine azure --lang en-GB | head -5"
        type_run_speak "spd-say -r -20 -o voicegarden-spd -y azure/en-GB-SoniaNeural 'Hello from Azure.'"
    fi
fi

hr "5 · word timing — every mark event, as it happens"
# Module-level drive: the same event stream the daemon relays to SSIP
# clients, independent of the speechd audio backend (pipewire-pulse
# drain quirk — see README).
want 5 && type_run "python3 scripts/demo/word-timing-module.py kokoro-en-v0_19#1 'Voice Garden speaks every word on time'"

if [ "$SCENE" = "all" ]; then
    hr "done"
    say "works with every Linux TTS app: Orca, Firefox, Foliate, anything SSIP"
fi
