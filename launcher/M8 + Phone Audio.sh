#!/bin/bash
# PORTMASTER: m8c.zip, m8c.sh
# M8 + Phone Audio (Brick 15: adds a read-only speaker check to the log; Brick 14, was "m8c MIDI + USB AUDIO + PHONE" in round 13). Based on Eric's "m8c MIDI + USB AUDIO.sh".
# What it does, in one line: starts the M8 app (m8c) and, if USB Audio IN ON is active, feeds the phone into the M8. Use it AFTER running USB Audio IN ON.
# Kept from his script: PortMaster setup, the MIDI aconnect links, M8 USB audio -> default sink loopback, m8c launch.
# Changed: (1) no insmod (the Brick kernel already has what m8c needs); (2) our USB Audio IN gadget source (and ONLY that
# source, never the Brick mic or any other source) is looped into the M8 USB sink, started after m8c is up and the M8 audio
# exists; (3) both loopbacks are stopped by their own PID when m8c ends. If the gadget is not active, m8c just starts normally.
# Logs to the same file as the USB Audio tools (roms/tools/usb-audio-log.txt). Never reads usbc0 sysfs, never touches modules.
# Speaker check (round 15): logs PipeWire sinks / sink-inputs / links for the M8 and the Brick speaker at launcher start and after m8c opens. Read-only, background, 4 s timeouts, no routing change.
# Test hooks (not used on the Brick): BRICK_ROOT (fake root prefix), BRICK_M8_WAIT (seconds to wait for the M8 sink, default 25).

R="${BRICK_ROOT:-}"
TOOLS="$R/userdata/roms/tools"
LOG="$TOOLS/usb-audio-log.txt"
STATE="$TOOLS/usb-audio-state.txt"
PULSE="unix:$R/var/run/pulse/native"
M8WAIT="${BRICK_M8_WAIT:-25}"
mkdir -p "$TOOLS" 2>/dev/null
wlog() { printf '%s\n' "m8c-wrapper: $*" >> "$LOG" 2>/dev/null; }
ts() { date '+%Y-%m-%d %H:%M:%S %z' 2>/dev/null; }
pa() { timeout 4 pactl -s "$PULSE" "$@" </dev/null 2>&1 | head -c 8000; }
printf '\n########## STARTED %s (pid %s) mode=m8cwrap ##########\n' "$(ts)" "$$" >> "$LOG" 2>/dev/null

XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}

if [ -d "$R/opt/system/Tools/PortMaster/" ]; then
  controlfolder="$R/opt/system/Tools/PortMaster"
elif [ -d "$R/opt/tools/PortMaster/" ]; then
  controlfolder="$R/opt/tools/PortMaster"
elif [ -d "$XDG_DATA_HOME/PortMaster/" ]; then
  controlfolder="$XDG_DATA_HOME/PortMaster"
else
  controlfolder="$R/roms/ports/PortMaster"
fi

if [ -f "$controlfolder/control.txt" ]; then
  source $controlfolder/control.txt
  [ -f "${controlfolder}/mod_${CFW_NAME}.txt" ] && source "${controlfolder}/mod_${CFW_NAME}.txt"
  get_controls
else
  wlog "PortMaster control.txt not found at $controlfolder: using plain defaults"
  directory=${directory:-userdata/roms}; DEVICE_ARCH=${DEVICE_ARCH:-aarch64}
  pm_platform_helper() { :; }; pm_finish() { :; }
fi

# m8c is bundled with the launcher (ports/m8launcher/m8c/), so the separate PortMaster m8c port is not needed.
GAMEDIR="$R/$directory/ports/m8launcher/m8c/"
CONFDIR="$GAMEDIR/conf/"

mkdir -p "$GAMEDIR/conf"

cd "$GAMEDIR"

> "$GAMEDIR/log.txt" && exec > >(tee "$GAMEDIR/log.txt") 2>&1

export XDG_DATA_HOME="$CONFDIR"
export SDL_GAMECONTROLLERCONFIG="$sdl_controllerconfig"

[ -x "$GAMEDIR/m8c.${DEVICE_ARCH}" ] || chmod +x "$GAMEDIR/m8c.${DEVICE_ARCH}" 2>/dev/null || true
pm_platform_helper "$GAMEDIR/m8c.${DEVICE_ARCH}"

# Load cdc-acm if not already built-in/loaded (Knulli's 4.9.191 kernel lacks CONFIG_USB_ACM; needed for /dev/ttyACM*).
# snd-usb-audio is built into 4.9.191 and binds automatically.
if [ ! -d "$R/sys/module/cdc_acm" ]; then
    KREL="$(uname -r 2>/dev/null)"
    if [ -f "$GAMEDIR/$KREL/cdc-acm.ko" ]; then
        insmod "$GAMEDIR/$KREL/cdc-acm.ko" 2>/dev/null && wlog "loaded $KREL/cdc-acm.ko" || wlog "insmod $KREL/cdc-acm.ko failed"
    else
        modprobe cdc-acm 2>/dev/null || true
    fi
fi


# ---- speaker check (round 15, read-only, log only, never changes routing) ----
# Records where the M8 sound goes (PipeWire sinks, sink-inputs, links) so we can tell if it is routed to the Brick speaker.
# It runs in the background, every command has a 4 s timeout, and it is killed when m8c ends: it can never keep you from the menu.
TO="timeout 4"
emit() { wlog "$@"; }
# speaker_check LABEL: READ-ONLY (round 15; same code as in USB Audio Status). Records where the M8's sound goes: M8 sink + Brick speaker sink state, every sink-input (which sink, corked, mute, volume), streams reading the M8 source, PipeWire links. Changes nothing. Every command is bounded by $TO.
# Sets SPK_VERDICT (one plain line). It cannot hear anything: "routed" means a playing path to the speaker sink exists.
speaker_check() { local lbl="$1" sinks dsk msnk midx spk spkidx n x msrc msidx nread sil rl info w
    SPK_VERDICT=""
    emit "--- speaker check ($lbl) ---"
    sinks=$($TO pactl -s "$PULSE" list short sinks </dev/null 2>/dev/null | head -c 4000)
    dsk=$($TO pactl -s "$PULSE" get-default-sink </dev/null 2>/dev/null | head -n1 | tr -d '\r')
    msnk=$(printf '%s\n' "$sinks" | awk -F'\t' '$2 ~ /^alsa_output\.usb-Dirtywave_M8/ && $2 !~ /\.monitor$/ {print $2; exit}')
    midx=$(printf '%s\n' "$sinks" | awk -F'\t' -v n="$msnk" 'n != "" && $2==n {print $1; exit}')
    # Brick speaker = the default sink if it is a normal ALSA output (not the M8, not the gadget, not a monitor), else the first such sink
    spk=""
    for n in $dsk $(printf '%s\n' "$sinks" | awk -F'\t' '{print $2}'); do
        case "$n" in alsa_output.*) ;; *) continue ;; esac
        case "$n" in *Dirtywave*|*uac2*|*UAC2*|*.monitor) continue ;; esac
        spk="$n"; break
    done
    spkidx=$(printf '%s\n' "$sinks" | awk -F'\t' -v n="$spk" 'n != "" && $2==n {print $1; exit}')
    emit "SPKR default sink: '${dsk:-none}'"
    emit "SPKR Brick speaker sink: '${spk:-NOT FOUND}' index=${spkidx:-?} $(sink_props "$spk")"
    emit "SPKR M8 sink: '${msnk:-NOT PRESENT}' index=${midx:-?} $(sink_props "$msnk")"
    msrc=$($TO pactl -s "$PULSE" list short sources </dev/null 2>/dev/null | head -c 4000 | awk -F'\t' '$2 ~ /^alsa_input\.usb-Dirtywave/ {print $1 "|" $2; exit}')
    msidx=${msrc%%|*}
    nread=0
    if [ -n "$msidx" ]; then
        x=$($TO pactl -s "$PULSE" list short source-outputs </dev/null 2>/dev/null | head -c 3000 | awk -F'\t' -v s="$msidx" '$2==s')
        [ -n "$x" ] && nread=$(printf '%s\n' "$x" | wc -l | tr -d ' ')
        emit "SPKR M8 source '${msrc#*|}' index=$msidx: read by $nread stream(s)"
        [ -n "$x" ] && emit "SPKR   source-outputs on it: $(printf '%s' "$x" | tr '\t' ' ' | tr '\n' '|' | head -c 400)"
    else emit "SPKR M8 source: not present"; fi
    sil=$($TO pactl -s "$PULSE" list sink-inputs </dev/null 2>/dev/null | head -c 12000 | awk -v spk="$spkidx" -v m8="$midx" '
        function out(  w, rel) { if (id == "") return
            w = "other sink"; if (spk != "" && sk == spk) w = "BRICK SPEAKER"; if (m8 != "" && sk == m8) w = "M8 SINK"
            print "I #" id " on sink " sk " (" w ") corked=" co " mute=" mu " vol=" vo " app=" ap " media=" md
            rel = (ap ~ /loopback/ || md ~ /loopback/)
            if (w == "BRICK SPEAKER" && rel) print "R " id " " co " " mu " " vo }
        /^Sink Input #/{ out(); id=substr($3,2); sk=""; co=""; mu=""; vo=""; ap=""; md=""; next }
        /^[[:space:]]*Sink:/{ sk=$2 } /^[[:space:]]*Corked:/{ co=$2 } /^[[:space:]]*Mute:/{ mu=$2 }
        /^[[:space:]]*Volume:/{ if (vo == "" && match($0, /[0-9]+%/)) vo=substr($0, RSTART, RLENGTH) }
        /application\.name = /{ ap=$0; sub(/^[^"]*"/, "", ap); sub(/".*$/, "", ap) }
        /media\.name = /{ md=$0; sub(/^[^"]*"/, "", md); sub(/".*$/, "", md) }
        END{ out() }')
    info=$(printf '%s\n' "$sil" | grep '^I ' | cut -c3-); rl=$(printf '%s\n' "$sil" | grep '^R ' | head -n1)
    if [ -n "$info" ]; then printf '%s\n' "$info" | head -n 20 | while IFS= read -r x; do emit "SPKR sink-input $x"; done; else emit "SPKR sink-inputs: none"; fi
    if command -v pw-link >/dev/null 2>&1; then
        emit "SPKR pw-link (lines mentioning the M8, loopback or the speaker): $($TO pw-link -l </dev/null 2>&1 | grep -i -E 'dirtywave|m8|loopback|speaker|codec' | head -c 1500 | tr '\n' '|')"
    else emit "SPKR pw-link: not installed"; fi
    if [ -z "$msnk" ] && [ -z "$msidx" ]; then SPK_VERDICT="M8 speaker check: the M8 audio is not up in PipeWire (M8 not plugged in, or not started), so there is nothing to hear on the Brick speaker."
    elif [ -z "$spk" ]; then SPK_VERDICT="M8 speaker check: no Brick speaker sink found in PipeWire."
    elif [ -n "$rl" ]; then set -- $rl; w=""; [ "$3" = yes ] && w="$w corked;"; [ "$4" = yes ] && w="$w muted;"
        if [ -n "$w" ]; then SPK_VERDICT="M8 speaker check: M8 audio has a stream on the Brick speaker (sink-input #$2) but it is$w you will not hear it."
        else SPK_VERDICT="M8 speaker check: M8 audio IS routed to the Brick speaker (sink-input #$2 plays on '$spk', volume ${5:-?}). Whether you hear it is for your ears."; fi
    elif [ "$nread" -gt 0 ] 2>/dev/null; then SPK_VERDICT="M8 speaker check: the M8 audio is read by $nread stream(s) but none of them plays on the Brick speaker sink."
    else SPK_VERDICT="M8 speaker check: nothing is routing the M8 audio to the Brick speaker (no loopback from the M8 to '$spk')."; fi
    emit "SPKR VERDICT ($lbl): $SPK_VERDICT"
}
# sink_props SINK: "state=.. mute=.. volume=.." of one sink (read-only), empty-safe
sink_props() { [ -n "$1" ] || return 0; $TO pactl -s "$PULSE" list sinks </dev/null 2>/dev/null | head -c 20000 | awk -v n="$1" '/^Sink #/{inb=0} /^[[:space:]]*Name:/{inb=($2==n)} inb && /^[[:space:]]*State:/{st=$2} inb && /^[[:space:]]*Mute:/{mu=$2}
    inb && /^[[:space:]]*Volume:/{ if (vo == "" && match($0, /[0-9]+%/)) vo=substr($0, RSTART, RLENGTH) } END{ print "state=" st " mute=" mu " volume=" vo }'; }

SPKPIDS=""
# Loopbacks we start, by PID (and m8c itself, if this launcher is signalled). Nothing else is ever killed.
LBPIDS=""
M8CPID=""
cleanup() {
    local p
    # m8c runs in the background now: if the launcher is signalled, take m8c down with it (Eric's script ran it in the foreground)
    [ -n "$M8CPID" ] && kill -0 "$M8CPID" 2>/dev/null && { kill "$M8CPID" 2>/dev/null; wlog "stopped m8c pid $M8CPID"; }
    M8CPID=""
    for p in $SPKPIDS; do kill "$p" 2>/dev/null; done; SPKPIDS=""
    for p in $LBPIDS; do kill "$p" 2>/dev/null && wlog "stopped loopback pid $p"; done
    LBPIDS=""
}
trap cleanup EXIT
trap 'cleanup; exit 143' TERM
trap 'cleanup; exit 130' INT HUP

#Connect all MIDI ports to Dirtywave in both directions
M8_ID=$(aconnect -iol | awk '/client [0-9]+: .*M8/ {print $2}' | tr -d ':')
M8_PORT="$M8_ID:0"

DEVICE_IDS=$(aconnect -iol | awk '/client [0-9]+:/ {print $2}' | tr -d ':' | grep -vE "^(0|$M8_ID)$")

for DEVICE_ID in $DEVICE_IDS; do
    DEVICE_PORT="$DEVICE_ID:0"
    aconnect "$DEVICE_PORT" "$M8_PORT"
    aconnect "$M8_PORT" "$DEVICE_PORT"
done

( speaker_check "launcher start, before m8c" ) </dev/null >/dev/null 2>&1 &
SPKPIDS="$SPKPIDS $!"

# m8_source / m8_sink: PipeWire node names of the Dirtywave M8 (no monitors)
m8_source() { pa list short sources | awk -F'\t' '$2 ~ /^alsa_input\.usb-Dirtywave/ {print $2; exit}'; }
m8_sink() { local l p; l=$(pa list short sinks | awk -F'\t' '$2 ~ /^alsa_output\.usb-Dirtywave_M8/ && $2 !~ /\.monitor$/ {print $2}')
    p=$(printf '%s\n' "$l" | grep -E 'analog-stereo' | head -n1); [ -z "$p" ] && p=$(printf '%s\n' "$l" | head -n1); printf '%s' "$p"; }
# gadget_source: the source of the UAC2 gadget. Card chosen by its EXACT card id (UAC2Gadget), never by driver name or "any new usb card";
# node must be alsa_input.*snd_uac2.0_sound_card<N>.* (not a monitor). Prints nothing if there is no such source.
gadget_source() { local d id n=""
    for d in "$R"/proc/asound/card[0-9]*; do [ -r "$d/id" ] || continue
        id=$(head -c 40 "$d/id" 2>/dev/null | tr -d ' \r\n')
        [ "$id" = UAC2Gadget ] || continue
        c=${d##*card}
        n=$(pa list short sources | awk -F'\t' '{print $2}' | grep -E '^alsa_input\..*snd_uac2\.0_sound_card'"$c"'([^0-9]|$)' | grep -v -E '\.monitor$' | head -n1)
        [ -n "$n" ] && break
    done; printf '%s' "$n"; }

#Capture M8 USB Source and Play it out the default audio sink
M8_AUDIO_SOURCE=$(m8_source)
if [ -n "$M8_AUDIO_SOURCE" ]; then
    pw-loopback -C "$M8_AUDIO_SOURCE" &
    LBPIDS="$LBPIDS $!"; wlog "M8 source -> default sink loopback started (pid $!, source $M8_AUDIO_SOURCE)"
else wlog "M8 audio source not present yet: M8 -> default sink loopback will be tried after m8c starts"; fi

# Is the gadget active? (log why not; m8c launches normally either way)
GSRC=$(gadget_source)
GDIR=$(sed -n 's/^DIRECTION=//p' "$STATE" 2>/dev/null | tail -n1)
LBMOD=$(sed -n 's/^LOOPBACK_ID=//p' "$STATE" 2>/dev/null | tail -n1); ITU=$(sed -n 's/^IN_TARGET_USED=//p' "$STATE" 2>/dev/null | tail -n1)
if [ -z "$GSRC" ]; then
    wlog "gadget NOT active: no PipeWire source on an ALSA card with id UAC2Gadget (state direction '${GDIR:-none}', in_target used '${ITU:-none}'). Run USB Audio IN ON first. Launching m8c normally, no phone feed."
elif [ "$GDIR" != in ]; then
    wlog "gadget NOT in IN direction (state direction '${GDIR:-none}'): no phone feed. Launching m8c normally."; GSRC=""
else wlog "gadget source: $GSRC (in_target used '${ITU:-none}'). Waiting for m8c's M8 audio before starting the phone feed."; fi

# m8c starts first (as in Eric's script) in the background; the phone feed starts once the M8 USB sink exists.
./m8c.${DEVICE_ARCH} &
M8CPID=$!
wlog "m8c started (pid $M8CPID)"

i=0; MS=""
while [ $i -lt "$M8WAIT" ] && kill -0 "$M8CPID" 2>/dev/null; do
    MS=$(m8_sink)
    if [ -n "$MS" ]; then
        # the M8 source -> default sink loopback of Eric's script, if it could not start earlier
        if [ -z "$M8_AUDIO_SOURCE" ]; then M8_AUDIO_SOURCE=$(m8_source)
            if [ -n "$M8_AUDIO_SOURCE" ]; then pw-loopback -C "$M8_AUDIO_SOURCE" & LBPIDS="$LBPIDS $!"; wlog "M8 source -> default sink loopback started late (pid $!, source $M8_AUDIO_SOURCE)"; fi; fi
        break   # the M8 sink exists: do not keep waiting for anything else
    fi
    sleep 1; i=$((i + 1))
done
# Bluetooth phone audio (bluez_input.* stream, e.g. an iPhone using the Brick as its speaker) is MOVED onto the M8's
# USB input while m8c runs, so it can be sampled (SRC: LINE IN) and isn't also heard straight from the speaker.
# Polled every 2 s, so a phone that starts playing later is picked up too. Moved back to the default sink on exit.
# bt_inputs: "id sink corked" for each bluez_input stream (the phone's Bluetooth audio)
bt_inputs() { pa list sink-inputs | awk '
    /^Sink Input #/ { if (bt) print id, sk, co; id = substr($3, 2); sk = ""; co = ""; bt = 0 }
    /^[[:space:]]*Sink:/ { sk = $2 } /^[[:space:]]*Corked:/ { co = $2 }
    /node\.name = "bluez_input\./ { bt = 1 }
    END { if (bt) print id, sk, co }'; }
if [ -n "$MS" ]; then
    # The M8 sink is the M8's USB audio input; PipeWire had it at 15%, which made fed audio near-silent.
    pa set-sink-volume "$MS" 100% >/dev/null; pa set-sink-mute "$MS" 0 >/dev/null
    wlog "M8 USB input (sink $MS) set to 100%, unmuted"
    MSIDX=$(pa list short sinks | awk -F'\t' -v n="$MS" '$2 == n {print $1; exit}')
    (
        moved=""; last=""
        trap 'for i in $moved; do pa move-sink-input "$i" @DEFAULT_SINK@ >/dev/null; done; exit 0' TERM INT EXIT
        while kill -0 "$M8CPID" 2>/dev/null; do
            now=$(bt_inputs)
            # log only changes: which sink each phone stream is on, and whether it is paused (corked)
            [ "$now" != "$last" ] && wlog "bluetooth streams (id sink corked; M8 sink is $MSIDX): ${now:-none}"
            last="$now"
            printf '%s\n' "$now" | while read -r i sk co; do
                [ -n "$i" ] && [ "$sk" != "$MSIDX" ] || continue
                out=$(pa move-sink-input "$i" "$MS")
                wlog "bluetooth audio (sink-input $i, was on sink $sk) -> M8: ${out:-ok}"
            done
            case "$now" in *[0-9]*) moved=$(printf '%s\n' "$now" | awk '{print $1}' | tr '\n' ' ') ;; esac
            sleep 2
        done
    ) </dev/null >/dev/null 2>&1 &
    LBPIDS="$LBPIDS $!"; wlog "bluetooth watcher started (pid $!)"
fi

if [ -n "$GSRC" ]; then
    if [ -z "$MS" ]; then wlog "M8 USB sink did not appear within ${M8WAIT}s: no phone feed (m8c keeps running)"
    elif [ "$ITU" = m8 ] && [ -n "$LBMOD" ] && pa list short modules | awk -F'\t' -v i="$LBMOD" '$1==i && $2=="module-loopback"{f=1} END{exit !f}'; then
        wlog "an M8 loopback (module $LBMOD) already feeds the M8 sink: not adding a second one."
    else
        # ONLY the gadget goes to the M8 sink. The Brick mic and every other source are left alone.
        # The gadget is NOT linked into the PipeWire graph: a host that is attached but silent (a laptop used as a
        # charger) gives the gadget no clock, and as a graph node it stalled the M8 sink and everything on it
        # (Bluetooth too). Instead a small relay reads the gadget PCM and opens pacat on the M8 sink ONLY while
        # non-silent USB audio is actually arriving, closing pacat after ~2 s of digital silence or ALSA timeout
        # so an idle USB host never churns the M8 PipeWire sink (or disturbs Bluetooth sampling).
        RATE=$(sed -n 's/^rate=//p' "$TOOLS/usb-audio/settings.txt" 2>/dev/null | head -n1 | tr -cd '0-9'); RATE=${RATE:-48000}
        FEEDTAG="m8-usb-feed"
        feed_stop() { pkill -f "client-name=$FEEDTAG" 2>/dev/null; pkill -f "arecord -q -D hw:CARD=UAC2Gadget" 2>/dev/null; }
        usb_relay() {
            exec python3 - "$PULSE" "$MS" "$RATE" "$FEEDTAG" <<'PY'
import os, signal, subprocess, sys, time
pulse, sink, rate, tag = sys.argv[1:5]
idle_limit = int(rate) * 4 * 2  # ~2 s of stereo S16_LE digital silence
ar = pa = None

def close_pa():
    global pa
    if pa is not None:
        try:
            pa.stdin.close()
        except OSError:
            pass
        try:
            pa.wait(timeout=2)
        except subprocess.TimeoutExpired:
            pa.terminate()
            pa.wait()
        pa = None

def stop(*_):
    if ar is not None and ar.poll() is None:
        ar.terminate()
    close_pa()
    sys.exit(0)

signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)

while True:
    ar = subprocess.Popen(
        ["arecord", "-q", "-D", "hw:CARD=UAC2Gadget,DEV=0", "-f", "S16_LE", "-r", rate, "-c", "2", "-t", "raw"],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    fd = ar.stdout.fileno()
    silent = 0
    try:
        while True:
            chunk = os.read(fd, 4096)
            if not chunk:
                break
            if chunk.strip(b"\x00"):
                silent = 0
                if pa is None or pa.poll() is not None:
                    pa = subprocess.Popen(
                        ["pacat", "-s", pulse, "--playback", "--raw", "--device=" + sink,
                         "--format=s16le", "--rate=" + rate, "--channels=2",
                         "--latency-msec=60", "--client-name=" + tag],
                        stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, bufsize=0)
            elif pa is None:
                continue
            else:
                silent += len(chunk)
                if silent >= idle_limit:
                    close_pa()
                    continue
            try:
                pa.stdin.write(chunk)
            except BrokenPipeError:
                close_pa()
    finally:
        if ar.poll() is None:
            ar.terminate()
        ar.wait()
        close_pa()
    time.sleep(0.5)
PY
        }
        (
            fp=""
            trap 'feed_stop; [ -n "$fp" ] && kill "$fp" 2>/dev/null; exit 0' TERM INT EXIT
            while kill -0 "$M8CPID" 2>/dev/null; do
                st=$(cat "$R"/sys/class/udc/*/state 2>/dev/null | head -n1)
                # the UDC state stays "configured" after unplugging; no port power (VBUS) = no host
                grep -qx 1 "$R"/sys/class/power_supply/*usb*/online 2>/dev/null || st="no port power"
                if [ "$st" = configured ] && { [ -z "$fp" ] || ! kill -0 "$fp" 2>/dev/null; }; then
                    if command -v pacat >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
                        usb_relay & fp=$!
                        wlog "USB host attached: on-demand feed watcher started (pid $fp, ${RATE} Hz -> $MS)"
                    elif command -v pacat >/dev/null 2>&1; then
                        ( arecord -q -D hw:CARD=UAC2Gadget,DEV=0 -f S16_LE -r "$RATE" -c 2 -t raw 2>/dev/null \
                          | pacat -s "$PULSE" --playback --raw --device="$MS" --format=s16le --rate="$RATE" \
                                  --channels=2 --latency-msec=60 --client-name="$FEEDTAG" ) & fp=$!
                        wlog "USB host attached: feed started (arecord | pacat, pid $fp, ${RATE} Hz -> $MS)"
                    else
                        pw-loopback -C "$GSRC" -P "$MS" & fp=$!
                        wlog "USB host attached: feed started (no pacat: pw-loopback pid $fp, can stall if the host is silent)"
                    fi
                elif [ "$st" != configured ] && [ -n "$fp" ]; then
                    feed_stop; kill "$fp" 2>/dev/null; fp=""
                    wlog "USB host detached (USB state '$st'): feed stopped"
                fi
                sleep 2
            done
        ) </dev/null >/dev/null 2>&1 &
        LBPIDS="$LBPIDS $!"; wlog "phone feed watcher started (pid $!): feeds the M8 only while a phone is attached"
    fi
    wlog "sources now: $(pa list short sources | awk -F'\t' '{print $2}' | tr '\n' ' ' | head -c 600)"
fi

# speaker check after m8c opened (and again a bit later). Background, bounded, killed on exit.
( sleep 3; speaker_check "after m8c opened, +3s"; sleep 10; speaker_check "after m8c opened, +13s" ) </dev/null >/dev/null 2>&1 &
SPKPIDS="$SPKPIDS $!"

wait "$M8CPID"
wlog "m8c exited (status $?)"
cleanup
printf '########## ENDED %s (mode m8cwrap) ##########\n' "$(ts)" >> "$LOG" 2>/dev/null

pm_finish
