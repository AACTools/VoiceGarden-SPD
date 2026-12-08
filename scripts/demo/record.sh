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

export VGSPD_BIN="${VGSPD_BIN:-voicegarden-spd}"
# Short on-camera commands: put the release dir on PATH so the typed
# lines read `voicegarden-spd model find …` instead of the full
# target/release path.
export PATH="$REPO/target/release:$PATH"
export SPEECHD_ADDRESS="unix_socket:$VGSOCK"
export DEMO_REFERENCE_WAV="${DEMO_REFERENCE_WAV:-$HOME/GitHub/AACTools/bristol-voice-cloning-workshop/audio/original/will-reference-5s.wav}"
# DEMO_AZURE_KEY / DEMO_AZURE_REGION come from the caller's environment.

PW=/usr/bin/pw-cli
PWR=/usr/bin/pw-record
METADATA=/usr/bin/pw-metadata

sink_id() { $PW ls Node 2>/dev/null | awk '/vg-demo-null/{found=1} found && /^\tid/{match($0,/id ([0-9]+)/,a); print a[1]; exit}'; }

cmd_setup() {
    mkdir -p "$OUT" "$OUT/conf"
    if [ -z "$(sink_id)" ]; then
        $PW create-node adapter "{ factory.name = support.null-audio-sink node.name = $SINK media.class = Audio/Sink audio.position = [ FL FR ] object.linger = true }"
    fi
    # speechd's pulse backend hangs in pa_drain on pipewire-pulse after the
    # first chunk (utterances truncate to ~0.3s — the drain quirk is worse
    # than lost events). Route the daemon through its ALSA backend into a
    # pulse-typed ALSA PCM on the null sink: full playback, no drain code.
    cat > "$OUT/conf/asound.conf" <<EOF
pcm.$SINK { type pulse device $SINK }
ctl.$SINK { type pulse }
EOF
    cat > "$OUT/conf/speechd.conf" <<EOF
AudioOutputMethod alsa
AudioALSADevice $SINK
LogLevel 3
EOF
    # take down any previous private daemon hard — a lingering one makes
    # the fresh start fail with "already running"
    local old
    for old in $(pgrep -f "speech-dispatcher .* $VGSOCK" 2>/dev/null; cat $VGPID 2>/dev/null); do
        kill -9 "$old" 2>/dev/null || true
    done
    for _ in $(seq 10); do pgrep -f "speech-dispatcher .* $VGSOCK" >/dev/null || break; sleep 0.5; done
    rm -f "$VGSOCK" "$VGPID"
    (setsid env ALSA_CONFIG_PATH="$OUT/conf/asound.conf" \
        speech-dispatcher -s -t 0 -S "$VGSOCK" -P "$VGPID" -C "$OUT/conf" \
        > "$OUT/daemon.log" 2>&1 < /dev/null &)
    for _ in $(seq 20); do [ -S "$VGSOCK" ] && break; sleep 1; done
    [ -S "$VGSOCK" ] && echo "private speechd on $VGSOCK (audio → $SINK via alsa)" || { echo "daemon failed"; exit 1; }
}

cmd_teardown() {
    kill "$(cat $VGPID 2>/dev/null)" 2>/dev/null || true
    kill "$(cat "$OUT/ffmpeg.pid" 2>/dev/null)" 2>/dev/null || true
    # NB: never touch default-sink metadata here — an empty-string value
    # breaks all pulse-client routing on the session (found the hard
    # way). The alsa-routed daemon needs no default-sink override at all.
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
frames = w.readframes(min(w.getnframes(), 48000 * 120 * w.getnchannels()))
a.frombytes(frames)
step = 48000 * w.getnchannels()  # ~1s hops
segs = 0
in_seg = False
loud = 0
for i in range(0, len(a), step):
    chunk = a[i:i + step]
    peak = max((abs(x) for x in chunk), default=0)
    if peak > 2000 and not in_seg:
        segs += 1
        in_seg = True
    elif peak <= 2000:
        in_seg = False
    if peak > 2000:
        loud += 1
        last = (i + step) // step
# a full demo utterance is >1.5s of speech; ~0.3s means playback
# truncated after the first chunk (the pulse drain quirk)
print(f"speech-segments {segs} loud {loud}s last {last}")
sys.exit(0 if segs > 0 and loud >= 2 else 1)
EOF
}

cmd_scene() {
    local n=$1
    local cast="$OUT/scene-$n.cast" wav="$OUT/scene-$n.wav" gif="$OUT/scene-$n.gif" mp4="$OUT/scene-$n.mp4"
    rm -f "$cast" "$wav" "$gif" "$mp4"
    # fresh daemon per scene: the drain quirk can stall the message loop
    cmd_setup
    # warm the module's model load off-camera: the first utterance in a
    # fresh module process pays the model load, which would otherwise
    # show as dead air mid-take
    local warmvoice=""
    case $n in
        2) warmvoice="piper-en_US-amy-low#0" ;;
        3) warmvoice="clone-demo#0" ;;
        4) warmvoice="azure/en-GB-SoniaNeural" ;;
    esac
    if [ -n "$warmvoice" ]; then
        timeout 15 spd-say -o voicegarden-spd -y "$warmvoice" "warmup" > /dev/null 2>&1 || true
        sleep 6
    fi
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
    local speech=0 speech_end=0
    if [ -s "$wav" ]; then
        if audio_has_speech "$wav" > "$OUT/scene-$n.audio-check"; then
            speech=1
            speech_end=$(awk '{print $NF}' "$OUT/scene-$n.audio-check")
            echo "  audio: $(cat "$OUT/scene-$n.audio-check")"
        else
            echo "  audio: silent (no speech captured)"
        fi
    fi
    # Real-time render: no idle collapsing, so the muxed audio stays in sync
    ~/.local/bin/agg "$cast" "$gif" 2>/dev/null && echo "  gif: $(du -h "$gif" | cut -f1)"
    if [ "$speech" = 1 ]; then
        # tpad clones the last frame so the video runs to the end of the
        # speech; -t ends it shortly after the last word — no clipped
        # audio, no dead tail.
        local dur=$((speech_end + 2))
        ffmpeg -y -loglevel error -i "$gif" -ss "$lead" -i "$wav" \
            -filter_complex "[0:v]tpad=stop_mode=clone:stop_duration=12[v]" \
            -map "[v]" -map 1:a -c:v libx264 -pix_fmt yuv420p -c:a aac \
            -t "$dur" "$mp4" \
            && echo "  mp4: $(du -h "$mp4" | cut -f1) (${dur}s)"
    fi
}

case "${1:-}" in
    setup)    cmd_setup ;;
    teardown) cmd_teardown ;;
    scene)    [ $# -ge 2 ] && cmd_scene "$2" || { echo "usage: record.sh scene N"; exit 2; } ;;
    *) echo "usage: record.sh setup|scene N|teardown"; exit 2 ;;
esac
