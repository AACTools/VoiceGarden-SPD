#!/usr/bin/env bash
# record.sh — record demo.sh scenes with asciinema + null-sink audio.
#
#   scripts/demo/record.sh setup            # null sink + private speechd
#   scripts/demo/record.sh scene 2          # record scene 2 (cast+gif+mp4)
#   scripts/demo/record.sh teardown         # restore the session
#
# Output lands in $OUT (default /tmp/opencode/demo-recordings).
# The private speechd runs on $VGSOCK with PULSE_SINK=vg-demo-null so
# audio plays into (and is captured from) the null sink regardless of
# the session's audio state — the pipewire-pulse drain quirk (README)
# only affects event completion, not playback or capture.

set -u
VGSOCK=${VGSOCK:-/tmp/opencode/vg.sock}
VGPID=/tmp/opencode/vg.pid
SINK=vg-demo-null
OUT=${OUT:-/tmp/opencode/demo-recordings}
REPO=$(cd "$(dirname "$0")/../.." && pwd)

export VGSPD_BIN="$REPO/target/release/voicegarden-spd"
export SPEECHD_ADDRESS="unix_socket:$VGSOCK"
export DEMO_REFERENCE_WAV="${DEMO_REFERENCE_WAV:-$HOME/GitHub/AACTools/bristol-voice-cloning-workshop/audio/original/will-reference-5s.wav}"
# DEMO_AZURE_KEY / DEMO_AZURE_REGION come from the caller's environment.

PW=/usr/bin/pw-cli
PWR=/usr/bin/pw-record
METADATA=/usr/bin/pw-metadata

sink_id() { $PW ls Node 2>/dev/null | awk '/vg-demo-null/{found=1} found && /^\tid/{match($0,/id ([0-9]+)/,a); print a[1]; exit}'; }

cmd_setup() {
    mkdir -p "$OUT"
    if [ -z "$(sink_id)" ]; then
        $PW create-node adapter "{ factory.name = support.null-audio-sink node.name = $SINK media.class = Audio/Sink audio.position = [ FL FR ] object.linger = true }"
    fi
    # take down any previous private daemon hard — a lingering one makes
    # the fresh start fail with "already running"
    local old
    for old in $(pgrep -f "speech-dispatcher .* $VGSOCK" 2>/dev/null; cat $VGPID 2>/dev/null); do
        kill -9 "$old" 2>/dev/null || true
    done
    for _ in $(seq 10); do pgrep -f "speech-dispatcher .* $VGSOCK" >/dev/null || break; sleep 0.5; done
    rm -f "$VGSOCK" "$VGPID"
    (setsid env PULSE_SINK="$SINK" speech-dispatcher -s -t 0 -S "$VGSOCK" -P "$VGPID" > "$OUT/daemon.log" 2>&1 < /dev/null &)
    for _ in $(seq 20); do [ -S "$VGSOCK" ] && break; sleep 1; done
    [ -S "$VGSOCK" ] && echo "private speechd on $VGSOCK (audio → $SINK)" || { echo "daemon failed"; exit 1; }
}

cmd_teardown() {
    kill "$(cat $VGPID 2>/dev/null)" 2>/dev/null || true
    kill "$(cat "$OUT/ffmpeg.pid" 2>/dev/null)" 2>/dev/null || true
    $METADATA -n settings 0 default.audio.sink '""' > /dev/null 2>&1
    $METADATA -n settings 0 default.configured.audio.sink '""' > /dev/null 2>&1
    local id
    id=$(sink_id); [ -n "$id" ] && $PW destroy "$id"
    systemctl --user restart speech-dispatcher.service 2>/dev/null || true
    echo "session restored"
}

audio_has_speech() {  # wav capture from the sink monitor
    python3 - "$1" <<'EOF'
import sys, wave, array
w = wave.open(sys.argv[1])
a = array.array('h')
frames = w.readframes(min(w.getnframes(), 48000 * 120))
a.frombytes(frames)
step = 48000 * w.getnchannels()  # ~1s hops
segs = 0
in_seg = False
for i in range(0, len(a), step):
    chunk = a[i:i + step]
    peak = max((abs(x) for x in chunk), default=0)
    if peak > 2000 and not in_seg:
        segs += 1
        in_seg = True
    elif peak <= 2000:
        in_seg = False
print("speech-segments", segs)
sys.exit(0 if segs > 0 else 1)
EOF
}

cmd_scene() {
    local n=$1
    local cast="$OUT/scene-$n.cast" wav="$OUT/scene-$n.wav" gif="$OUT/scene-$n.gif" mp4="$OUT/scene-$n.mp4"
    rm -f "$cast" "$wav" "$gif" "$mp4"
    # fresh daemon per scene: the drain quirk can stall the message loop
    cmd_setup
    # Audio capture: ffmpeg's pulse input on the null-sink monitor.
    # (pw-record ignores --target for sinks and silently captures the
    # default source instead — found the hard way.)
    local lead=1
    (setsid ffmpeg -loglevel error -f pulse -i "$SINK.monitor" -y "$wav" > /dev/null 2>&1 & echo $! > "$OUT/ffmpeg.pid")
    sleep "$lead"
    ( cd "$REPO" && SCENE=$n asciinema rec --overwrite --quiet -c "bash scripts/demo/demo.sh" "$cast" )
    # margin: the daemon may still be finishing the last utterance
    sleep 4
    kill "$(cat "$OUT/ffmpeg.pid" 2>/dev/null)" 2>/dev/null || true
    sleep 0.5

    echo "--- verify scene $n"
    if [ ! -s "$cast" ]; then echo "FAIL: empty cast"; return 1; fi
    if grep -aq "702 END" "$cast"; then echo "  word-timing events: ok"; fi
    local speech=0
    if [ -s "$wav" ]; then
        if audio_has_speech "$wav" > "$OUT/scene-$n.audio-check"; then
            speech=1
            echo "  audio: $(cat "$OUT/scene-$n.audio-check")"
        else
            echo "  audio: silent (no speech captured)"
        fi
    fi
    # Real-time render: no idle collapsing, so the muxed audio stays in sync
    ~/.local/bin/agg "$cast" "$gif" 2>/dev/null && echo "  gif: $(du -h "$gif" | cut -f1)"
    if [ "$speech" = 1 ]; then
        ffmpeg -y -loglevel error -ss "$lead" -i "$gif" -i "$wav" \
            -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest "$mp4" \
            && echo "  mp4: $(du -h "$mp4" | cut -f1)"
    fi
}

case "${1:-}" in
    setup)    cmd_setup ;;
    teardown) cmd_teardown ;;
    scene)    [ $# -ge 2 ] && cmd_scene "$2" || { echo "usage: record.sh scene N"; exit 2; } ;;
    *) echo "usage: record.sh setup|scene N|teardown"; exit 2 ;;
esac
