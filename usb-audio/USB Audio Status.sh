#!/bin/bash
MODE=status
# ---- common body (identical in ON and OFF; the MODE line above decides) ----
# USB Audio OUT ON/OUT OFF/Status + IN ON/IN OFF for the TrimUI Brick (Knulli Scarab). Round 14.
# Ends within the watchdog (ON 30 s, or 95 s with debug=1; OFF 75 s, Status 60 s) no matter what. Always exits 0.
# settings.txt debug=0 (default): ON = steps + a short (max 5 s) wait for UDC 'configured', no diagnostics/evidence.
# debug=1: ON also runs the 40 s diagnostics sampling and the evidence block.
# MODE=outon|outoff|status (USB Audio OUT: the Brick plays to the phone) or inon|inoff (USB Audio IN: the phone plays to the Brick). Status is read-only (reads otg_role only; may mount debugfs).
# Test hooks (not used on the Brick): BRICK_ROOT (fake root prefix), BRICK_FAIL=<step>,
#   BRICK_UNAME_R (fake kernel release), BRICK_WATCHDOG_SECS (default on 30 / on with debug=1 95, off 75, status 60),
#   BRICK_DIAG_SECS / BRICK_DIAG_STEP (diagnostics length/interval, default 40/2).

# MODE=outon|outoff|status|inon|inonm8|inoff|m8relink. inonm8 = IN ON that forces in_target=m8 for this run whatever settings.txt says (round 13). ACT = on|off|status, DIRN = out (phone hears the Brick) | in (phone sends audio to the Brick).
FORCE_M8=0
case "$MODE" in inonm8) ACT=on; DIRN=in; FORCE_M8=1 ;; inon) ACT=on; DIRN=in ;; inoff) ACT=off; DIRN=in ;; outon) ACT=on; DIRN=out ;; outoff) ACT=off; DIRN=out ;; *) ACT="$MODE"; DIRN=out ;; esac
R="${BRICK_ROOT:-}"
TOOLS="$R/userdata/roms/tools"
LOG="$TOOLS/usb-audio-log.txt"
STATE="$TOOLS/usb-audio-state.txt"
DIR="$TOOLS/usb-audio"
SETTINGS="$DIR/settings.txt"
CFGROOT="$R/sys/kernel/config"
CFG="$CFGROOT/usb_gadget"
UDCDIR="$R/sys/class/udc"
USBC="$R/sys/devices/platform/soc/usbc0"
GNAME=brickaudio
G="$CFG/$GNAME"
# debug flag from settings.txt (read here because the watchdog length depends on it)
DEBUG=$(sed -n 's/^debug=//p' "$SETTINGS" 2>/dev/null | head -n1 | tr -cd '0-9')
[ "$DEBUG" = 1 ] || DEBUG=0
case "$ACT" in on) if [ "$DEBUG" = 1 ]; then WDDEF=95; else WDDEF=30; fi ;; status) WDDEF=60 ;; m8relink) WDDEF=20 ;; *) WDDEF=75 ;; esac
WD="${BRICK_WATCHDOG_SECS:-$WDDEF}"
SELF="$0"
ts() { date '+%Y-%m-%d %H:%M:%S %z' 2>/dev/null; }

if [ "$1" = "--worker" ]; then
    trap '' HUP
    exec </dev/null
    export LANG=C XDG_RUNTIME_DIR="$R/var/run"
    PULSE="unix:$R/var/run/pulse/native"
    START=$SECONDS; SEENREG=""
    BUDGET=30   # ON stops starting new steps after this many seconds (diagnostics + OFF come after)
    [ "$DEBUG" = 1 ] || BUDGET=15   # debug=0: watchdog is 30 s; leave room for the confirmation wait and the failure-path OFF
    if timeout -k 1 1 true >/dev/null 2>&1; then TO="timeout -k 1 4"; TO8="timeout -k 1 8"
    elif timeout 1 true >/dev/null 2>&1; then TO="timeout 4"; TO8="timeout 8"
    else TO=""; TO8=""; fi

    # say = log a line, then sync, so a kernel crash still shows the last step reached
    say() { printf '%s\n' "$*" >> "$LOG"; timeout 5 sync </dev/null >/dev/null 2>&1; }
    # run <cmd...>: echoed, bounded (4 s), output captured, exit code logged; returns the command's status
    RC=0
    run() { say "\$ $*"; local out; out=$($TO "$@" </dev/null 2>&1 | head -c 4000; exit "${PIPESTATUS[0]}"); RC=$?
        [ -n "$out" ] && say "$out"; say "[exit $RC]"; return $RC; }
    run8() { local T="$TO"; TO="$TO8"; run "$@"; local r=$?; TO="$T"; return $r; }
    # put VALUE FILE: bounded write (a stuck configfs write must not hang us)
    put() { say "write '$1' > ${2#$R}"; $TO bash -c 'printf "%s\n" "$1" > "$2"' _ "$1" "$2" </dev/null 2>&1 | head -c 500 >> "$LOG"
        local r=${PIPESTATUS[0]}; [ "$r" = 0 ] || say "[write failed, exit $r]"; return $r; }
    # getk KEY: value from the state file (last one wins)
    getk() { [ -r "$STATE" ] && sed -n "s/^$1=//p" "$STATE" | tail -n 1; }
    putk() { printf '%s=%s\n' "$1" "$2" >> "$STATE"; }
    failhook() { [ "$BRICK_FAIL" = "$1" ] && { say "TEST HOOK: forcing failure at step '$1'"; return 0; }; return 1; }
    timeleft() { [ $((SECONDS - START)) -lt $BUDGET ]; }
    pa() { $TO pactl -s "$PULSE" "$@" </dev/null 2>&1 | head -c 8000; }
    udc_bound() { [ -n "$(tr -d ' \t\n' < "$1/UDC" 2>/dev/null)" ]; }
    otg_role() { $TO cat "$USBC/otg_role" </dev/null 2>&1 | head -c 40 | tr -d "\n"; }
    ensure_configfs() {
        [ -d "$CFG" ] && return 0
        say "configfs usb_gadget missing, mounting configfs"
        run mount -t configfs none "$CFGROOT"; [ -d "$CFG" ]
    }

    # teardown_gadget DIR: unbind, then remove in configfs order. Works for any gadget (ours or Knulli's g1).
    teardown_gadget() {
        local g="$1" c f s
        say "teardown of ${g#$R}"
        if udc_bound "$g"; then
            if [ -n "$PREUNBIND_CARDS" ]; then   # PipeWire can reopen the PCM after suspend: check again right before the unbind
                local o2; o2=$(pcm_open_list $PREUNBIND_CARDS)
                if [ -n "$o2" ]; then say "PCM reopened after the first check"; busy_bail "$o2" "$PREUNBIND_CARDS" "$PREUNBIND_TGT" "$PREUNBIND_DIRN"; return 2; fi
                say "[$(ots)] PCM still closed right before unbind"
            fi
            say "[$(ots)] unbinding UDC"; put "" "$g/UDC"; say "[$(ots)] UDC unbind returned"; fi
        for c in "$g"/configs/*; do [ -d "$c" ] || continue
            for f in "$c"/*; do [ -L "$f" ] && run unlink "$f"; done; done
        for c in "$g"/configs/*; do [ -d "$c" ] || continue
            for s in "$c"/strings/*; do [ -d "$s" ] && run rmdir "$s"; done
            run rmdir "$c"; done
        for f in "$g"/functions/*; do [ -d "$f" ] && run rmdir "$f"; done
        for s in "$g"/strings/*; do [ -d "$s" ] && run rmdir "$s"; done
        run rmdir "$g"
        if [ -d "$g" ]; then say "!! gadget dir ${g#$R} still exists"; return 1; fi
        say "[$(ots)] gadget ${g#$R} removed (configfs rmdir done)"; return 0
    }

    # ---------------- OFF logic (also the failure path of ON) ----------------
    # ots: timestamp for OFF sub-steps (nanoseconds if date supports %N) plus seconds since the worker started
    ots() { local t; t=$(date +%T.%N 2>/dev/null); case "$t" in ""|*N*) t=$(date +%T 2>/dev/null) ;; esac; printf '%s (+%ss)' "$t" "$((SECONDS - START))"; }
    # holders ARGS...: bounded fuser -v on the given device nodes (who holds the sound card)
    holders() { if command -v fuser >/dev/null 2>&1; then $TO fuser -v "$@" </dev/null 2>&1 | head -c 1500; else printf '(fuser not available)'; fi; }
    # card_is_uac2 N: true only if card N is the UAC2 gadget (card<N>/id or the id inside [..] of the /proc/asound/cards entry says uac2; the driver column is NEVER used: with in_card_name=usbaudio it reads USB-Audio, same as the M8). Never "any new card", never a generic usb card (Dirtywave M8 etc.).
    card_is_uac2() { local c="$1" id l
        id=$(head -c 60 "$R/proc/asound/card$c/id" 2>/dev/null | tr 'A-Z' 'a-z'); case "$id" in *uac2*) return 0 ;; esac
        l=$(sed -n "/^ *$c \[/p" "$R/proc/asound/cards" 2>/dev/null | head -n1 | sed 's/^[^[]*\[\([^]]*\)\].*/\1/' | tr 'A-Z' 'a-z'); case "$l" in *uac2*) return 0 ;; esac
        return 1; }
    # gadget_cards: card numbers that are the UAC2 gadget (derived at runtime, never trusted from state)
    gadget_cards() { local c o=""; for c in $(cards); do card_is_uac2 "$c" && o="$o$c "; done; printf '%s' "$o"; }
    # is_gadget_name NAME: a PipeWire node name that can only be our gadget (platform_snd_uac2) or our own fallback module
    is_gadget_name() { case "$1" in *platform_snd_uac2*|brick_uac2|brick_uac2_in) return 0 ;; esac; return 1; }
    # gadget_node sinks|sources CARD: the PipeWire node of THAT card: name has platform_snd_uac2 AND sound_card<CARD> (no digit after), else a pactl alsa.card == CARD property. Monitors excluded.
    gadget_node() { local k="$1" c="$2" n
        n=$(pa list short "$k" | awk '{print $2}' | grep -E 'platform_snd_uac2' | grep -E "sound_card${c}([^0-9]|\$)" | grep -v -E '\.monitor$' | head -n1)
        if [ -z "$n" ]; then
            n=$($TO pactl -s "$PULSE" list "$k" </dev/null 2>/dev/null | awk -v c="$c" '/^(Sink|Source) #/{nm=""} /^[[:space:]]*Name:/{nm=$2} index($0, "alsa.card = \"" c "\"") && nm != "" && nm !~ /\.monitor$/ {print nm; exit}')
        fi
        printf '%s' "$n"; }
    # log_rejects sinks|sources CHOSEN CARD: say why every other node was not used
    log_rejects() { local k="$1" ch="$2" c="$3" n
        for n in $(pa list short "$k" | awk '{print $2}' | grep -v -E '\.monitor$'); do
            [ "$n" = "$ch" ] && continue; say "rejected $k node '$n': not the UAC2 gadget (gadget is ALSA card $c)"; done; }
    # pcm_open_list CARDS...: prints PCM substreams of those cards that are not closed. Closed = first non-empty status line starts with "closed" (any case); anything else is open.
    pcm_open_list() { local c f l; for c in "$@"; do for f in "$R"/proc/asound/card"$c"/pcm*/sub*/status; do [ -r "$f" ] || continue
            l=$(grep -m1 -v '^[[:space:]]*$' "$f" 2>/dev/null | head -c 100 | tr 'A-Z' 'a-z'); case "$l" in closed*) ;; *) printf '%s: %s; ' "${f#$R}" "${l:-(empty)}" ;; esac; done; done; }
    # busy_bail: gadget PCM still open: re-enable the node we suspended, keep everything bound
    busy_bail() { # busy_bail OPENLIST CARDS TGT DIRN
        say "[$(ots)] !! gadget audio still in use by: $(holders "$R"/dev/snd/pcmC[0-9]*D*) [still open: $1]; close CCT/M8 and run USB Audio OUT OFF / IN OFF again"
        if [ -n "$3" ]; then
            local t; for t in $3; do
                if [ "$4" = in ]; then run pactl -s "$PULSE" suspend-source "$t" 0; else run pactl -s "$PULSE" suspend-sink "$t" 0; fi
                say "unsuspended $t: USB audio ($4) stays ON"; done
        fi
        in_restore_profile
        say "OFF stopped: gadget left bound, module left loaded, state file kept. Nothing further was touched."
        say "--- OFF logic stopped (PCM busy) ---"
    }
    # OFF never blocks: every command is bounded. Returns 1 (and leaves everything bound) if an app still holds the gadget PCM.
    do_off() {
        say "--- OFF logic ---"; PREUNBIND_CARDS=""
        local lb als gone=0 pre ps pks dirn tgt card cards i open rc refc gsrc gsnk
        if [ ! -r "$STATE" ]; then say "no state file (nothing recorded as ON)"; fi
        lb=$(getk LOOPBACK_ID); als=$(getk ALSASINK_ID)
        ps=$(getk PRIOR_DEFAULT_SOURCE); pks=$(getk PRIOR_DEFAULT_SINK)
        dirn=$(getk DIRECTION); [ -z "$dirn" ] && dirn=out
        card=$(getk CARD)
        say "[$(ots)] OFF step 1: who holds the sound card (before any change)"
        if [ "$ACT" = off ]; then
            run pactl -s "$PULSE" list short source-outputs
            run pactl -s "$PULSE" list short sink-inputs
        fi
        say "fuser -v /dev/snd/*: $(holders "$R"/dev/snd/*)"
        # exact identification at runtime: the UAC2 card from /proc/asound/cards, then its node. State values that are not gadget names are ignored.
        cards=$(gadget_cards); card=""; gsrc=""; gsnk=""
        say "gadget ALSA card(s) derived from /proc/asound/cards: '${cards:-none}' (state CARD '$(getk CARD)' ignored)"
        local nc=0 gn; for i in $cards; do [ -z "$card" ] && card=$i; nc=$((nc + 1))
            gn=$(gadget_node sources "$i"); [ -n "$gn" ] && gsrc="$gsrc $gn"; gn=$(gadget_node sinks "$i"); [ -n "$gn" ] && gsnk="$gsnk $gn"; done
        [ $nc -gt 1 ] && say "!! $nc UAC2 cards found ($cards): checking and suspending ALL of them, unbind is refused if any PCM is open"
        for i in "$(getk GADGET_SOURCE)" "$(getk GADGET_SINK)"; do
            [ -z "$i" ] && continue
            if is_gadget_name "$i"; then say "state records gadget node '$i' (used only for the 'is the default ours?' check)"
            else say "!! state records '$i' which is not a gadget node (no platform_snd_uac2): ignored, will not be touched"; fi; done
        say "[$(ots)] OFF step 2: restore defaults BEFORE touching modules (only if the current default is OUR gadget node)"
        # restore rule: the CURRENT default still names a gadget node (platform_snd_uac2, or our brick_uac2 fallback; stale/dead too) -> restore prior, else the internal codec node. A non-gadget default is never touched.
        local cds cs tgt2
        cds=$(default_source)
        if is_gadget_name "$cds"; then
            tgt2="$ps"; is_gadget_name "$tgt2" && tgt2=""
            [ -z "$tgt2" ] && tgt2=$(sources | awk '{print $2}' | grep -E 'soc_sndcodec' | grep -v -E '\.monitor$' | head -n1) && say "no usable prior default source, using the internal codec source '$tgt2'"
            if [ -n "$tgt2" ]; then
                say "default source '$cds' is a gadget node, restoring '$tgt2'"
                run pactl -s "$PULSE" set-default-source "$tgt2"
                say "default source now: '$(default_source)' (wanted '$tgt2')"
            else say "!! default source '$cds' is a gadget node but no prior/internal source known, not changed"; fi
        else say "default source '${cds:-none}' is not a gadget node, not touched"; fi
        cs=$(default_sink)
        if is_gadget_name "$cs"; then
            tgt2="$pks"; is_gadget_name "$tgt2" && tgt2=""
            [ -z "$tgt2" ] && tgt2=$(sinks | awk '{print $2}' | grep -E 'soc_sndcodec' | head -n1) && say "no usable prior default sink, using the internal codec sink '$tgt2'"
            if [ -n "$tgt2" ]; then
                say "default sink '$cs' is a gadget node, restoring '$tgt2'"
                run pactl -s "$PULSE" set-default-sink "$tgt2"
                say "default sink now: '$(default_sink)' (wanted '$tgt2')"
            else say "!! default sink '$cs' is a gadget node but no prior/internal sink known, not changed"; fi
        else say "default sink '${cs:-none}' is not a gadget node, not touched"; fi
        say "[$(ots)] OFF step 3: unload our loopback / alsa module (in_target used: '$(getk IN_TARGET_USED)'; apps mode has no loopback)"
        [ -n "$lb" ] && run pactl -s "$PULSE" unload-module "$lb"
        [ -n "$als" ] && run pactl -s "$PULSE" unload-module "$als"
        ensure_configfs
        if [ -d "$G" ]; then
            say "[$(ots)] OFF step 4: suspend the gadget node so PipeWire releases the PCM, wait for it to close"
            if [ "$dirn" = in ]; then tgt="$gsrc"; for i in $tgt; do run pactl -s "$PULSE" suspend-source "$i" 1; done
            else tgt="$gsnk"; for i in $tgt; do run pactl -s "$PULSE" suspend-sink "$i" 1; done; fi
            [ -z "$tgt" ] && say "no gadget node found for card '${card:-none}': nothing suspended (no other device is ever touched)"
            if [ -z "$cards" ]; then say "no UAC2 card in /proc/asound/cards: its PCM cannot be open, proceeding"
            else
                i=0
                while :; do
                    open=$(pcm_open_list $cards)
                    [ -z "$open" ] && break
                    [ $i -ge 5 ] && break
                    sleep 1; i=$((i + 1))
                done
                if [ -z "$open" ]; then say "[$(ots)] gadget PCM closed (card(s) $cards, after ${i}s)"
                else busy_bail "$open" "$cards" "$tgt" "$dirn"; return 1; fi
            fi
            PREUNBIND_CARDS="$cards"; PREUNBIND_TGT="$tgt"; PREUNBIND_DIRN="$dirn"
            say "[$(ots)] OFF step 5: unbind UDC, remove configfs gadget"
            teardown_gadget "$G"; rc=$?
            if [ $rc = 2 ]; then return 1; fi
            [ $rc = 0 ] && gone=1
            in_restore_profile
        else say "no $GNAME gadget present"; fi
        pre=$(getk MODULE_PRELOADED)
        if grep -q '^usb_f_uac2 ' "$R/proc/modules" 2>/dev/null; then
            refc=$(sed -n 's/^usb_f_uac2 [0-9]* \([0-9]*\) .*/\1/p' "$R/proc/modules" | head -n1)
            say "usb_f_uac2 refcount: '${refc:-unknown}'"
            if [ "$pre" = 1 ]; then say "usb_f_uac2 was already loaded before ON, leaving it"
            elif [ "$refc" != 0 ]; then say "!! usb_f_uac2 refcount is '${refc:-unknown}' (not 0): NOT running rmmod, leaving module loaded"
            elif [ "$gone" = 1 ] || [ "$pre" = 0 ]; then
                say "[$(ots)] OFF step 5c: rmmod usb_f_uac2"
                run rmmod usb_f_uac2 || say "!! rmmod failed (busy?), leaving module loaded"
            else say "usb_f_uac2 loaded, origin unknown and no gadget of ours removed: leaving it"; fi
        else say "usb_f_uac2 not loaded"; fi
        if [ "$(getk ROLE_FORCED)" = 1 ]; then
            # sunxi quirk: READING usb_null switches the port back to role "null" (the recorded prior role). Never read usb_host.
            say "[$(ots)] restoring USB role (prior otg_role='$(getk PRIOR_OTG_ROLE)') by reading usb_null"
            run cat "$USBC/usb_null"; say "otg_role now: $(otg_role)"
        else say "USB role was not forced by us, not touching usbc0"; fi
        [ -r "$STATE" ] && mv -f "$STATE" "$STATE.last" 2>/dev/null
        say "[$(ots)] --- OFF logic done ---"
        return 0
    }

    # ---------------- ON steps ----------------
    BOARD=""
    find_board() {
        local m c u=no
        m=$(cat "$R/boot/boot/knulli.board" 2>/dev/null | head -c 100)
        [ -z "$m" ] && m=$(tr -d '\000' < "$R/sys/firmware/devicetree/base/model" 2>/dev/null | head -c 100)
        c=$(tr '\000' ' ' < "$R/sys/firmware/devicetree/base/compatible" 2>/dev/null | head -c 200)
        [ -r "$USBC/usb_device" ] && u=yes
        if [ "$u" = yes ]; then
            BOARD=trimui-brick
        else
            case "$c $m" in *allwinner,a133*|*sun50iw10*|*[Bb]rick*) BOARD=trimui-brick ;; *) BOARD="" ;; esac
        fi
        say "board model='$m' compatible='$c' usbc0=$u -> '$BOARD'"
    }
    s_check() {
        failhook check && return 1
        local rel ko vm
        rel="${BRICK_UNAME_R:-$(uname -r 2>/dev/null)}"; say "kernel release: $rel"
        find_board
        [ -z "$BOARD" ] && { say "!! unknown board, no module for it: refusing"; return 1; }
        local kn=usb_f_uac2.ko sy cn
        if [ "$DIRN" = in ]; then
            sy=$(sed -n 's/^in_sync=//p' "$SETTINGS" 2>/dev/null | head -n1 | tr -d ' \r\n' | tr A-Z a-z)
            case "$sy" in async) INSYNC=async; kn=usb_f_uac2_capture_async.ko ;; adaptive|"") INSYNC=adaptive; kn=usb_f_uac2_capture.ko ;;
                *) say "settings in_sync '$sy' not allowed, using adaptive"; INSYNC=adaptive; kn=usb_f_uac2_capture.ko ;; esac
            say "in_sync=$INSYNC -> $kn"
            cn=$(sed -n 's/^in_card_name=//p' "$SETTINGS" 2>/dev/null | head -n1 | tr -d ' \r\n' | tr A-Z a-z)
            case "$cn" in usbaudio) [ "$INSYNC" = async ] && say "in_card_name=usbaudio: the usbaudio variant is adaptive-only, using it (in_sync=async ignored)"
                    INSYNC=adaptive; kn=usb_f_uac2_capture_usbaudio.ko; say "in_card_name=usbaudio -> $kn (card driver column reads USB-Audio, id stays UAC2Gadget)" ;;
                uac2|"") ;; *) say "settings in_card_name '$cn' not allowed, using uac2" ;; esac
        fi
        ko="$DIR/modules/$BOARD/$rel/$kn"
        if [ ! -f "$ko" ] && [ "$BOARD" = trimui-brick ] && [ "$rel" = 4.9.191 ]; then ko="$DIR/$kn"; fi
        [ -f "$ko" ] || { say "!! no $kn for $BOARD / $rel: refusing"; return 1; }
        [ "$rel" = 4.9.191 ] || { say "!! kernel is '$rel', module is built for 4.9.191: refusing"; return 1; }
        if command -v modinfo >/dev/null 2>&1; then
            vm=$($TO modinfo -F vermagic "$ko" </dev/null 2>/dev/null | head -n1)
            say "module vermagic: '$vm'"
            case "$vm" in "$rel "*|"$rel") ;; *) say "!! vermagic does not match $rel: refusing"; return 1 ;; esac
        else say "modinfo not available, vermagic not checked"; fi
        KO="$ko"; say "using module $KO ($(wc -c < "$KO" 2>/dev/null | tr -d ' ') bytes)"; return 0
    }
    # OUT and IN are mutually exclusive: refuse (touching nothing) while the other direction is active.
    s_exclusive() {
        local cur
        if [ -r "$STATE" ]; then
            cur=$(getk DIRECTION); [ -z "$cur" ] && cur=out
            if [ "$cur" != "$DIRN" ] && { [ -d "$G" ] || grep -q '^usb_f_uac2 ' "$R/proc/modules" 2>/dev/null; }; then
                REFUSED=1
                if [ "$DIRN" = in ]; then say "!! USB Audio OUT is active (state says '$cur'). Run USB Audio OUT OFF first, then USB Audio IN ON. Nothing was changed."
                else say "!! USB Audio IN is active (state says '$cur'). Run USB Audio IN OFF first, then USB Audio OUT ON. Nothing was changed."; fi
                return 1
            fi
        fi
        say "direction $DIRN: no conflicting direction active"; return 0
    }
    s_state() {
        say "recording prior state to ${STATE#$R}"
        [ -r "$STATE" ] && [ -d "$G" ] && { say "stale ON state and gadget found: running OFF first"; do_off || { say "!! stale gadget still in use, cannot start ON"; return 1; }; }
        : > "$STATE"
        putk DIRECTION "$DIRN"
        putk PRIOR_USBMODE "$($TO knulli-settings-get system.usbmode </dev/null 2>/dev/null | head -c 40 | tr -d '\r\n')"
        local gl="" g
        for g in "$CFG"/*; do [ -d "$g" ] && gl="$gl $(basename "$g")=[$(tr -d '\n' < "$g/UDC" 2>/dev/null)]"; done
        putk PRIOR_GADGETS "$gl"
        putk PRIOR_UDC_LIST "$(ls "$UDCDIR" 2>/dev/null | tr '\n' ' ')"
        putk PRIOR_DEFAULT_SINK "$(pa info | sed -n 's/^Default Sink: *//p' | head -n1)"
        if grep -q '^usb_f_uac2 ' "$R/proc/modules" 2>/dev/null; then putk MODULE_PRELOADED 1; else putk MODULE_PRELOADED 0; fi
        say "state file:"; say "$(cat "$STATE")"
        putk DMESG_START "$DMESG_N"
    }
    s_usbmode() {
        failhook usbmode && return 1
        local um g
        um=$(getk PRIOR_USBMODE)
        if [ -n "$um" ] && [ "$um" != off ]; then
            say "!! Knulli USB Mode is '$um'. Set USB Mode to Off (Device Settings > USB Mode) first, then run this again. Nothing was changed."
            return 1
        fi
        ensure_configfs || { say "!! cannot mount configfs"; return 1; }
        for g in "$CFG"/*; do [ -d "$g" ] || continue
            [ "$(basename "$g")" = "$GNAME" ] && continue
            say "!! another gadget exists ($(basename "$g")), refusing to touch it. Nothing was changed."; return 1; done
        return 0
    }
    # sunxi BSP quirk: READING usbc0/usb_device switches the port to device role (usb_null: back to null). Never read usb_host.
    s_role() {
        failhook role && return 1
        local before after
        before=$(otg_role); putk PRIOR_OTG_ROLE "$before"; say "otg_role before: '$before'"
        putk ROLE_FORCED 1   # set first: OFF restores even if the read below dies half way
        run cat "$USBC/usb_device" || return 1
        sleep 1
        after=$(otg_role); say "otg_role after: '$after'"
        say "UDC state after role switch: $(cat "$UDCDIR"/*/state 2>/dev/null | head -n 3 | tr '\n' ' ')"
        return 0
    }
    s_insmod() {
        failhook insmod && return 1
        if grep -q '^usb_f_uac2 ' "$R/proc/modules" 2>/dev/null; then say "usb_f_uac2 already loaded"; [ "$DIRN" = in ] && say "WARNING: a usb_f_uac2 was already loaded; if it is the playback variant, IN will not capture"; return 0; fi
        run insmod "$KO" || return 1
        grep -q '^usb_f_uac2 ' "$R/proc/modules" 2>/dev/null || { say "!! module not in /proc/modules after insmod"; return 1; }
        return 0
    }
    # settings_report: which settings file was read, its md5, the raw in_target= line, the in_target the settings give, and the value the last IN ON really used (from the state file). Read-only.
    settings_report() { local md raw it im eff u f
        if [ ! -r "$SETTINGS" ]; then say "SETTINGS FILE: ${SETTINGS#$R} NOT FOUND (defaults apply: in_target=apps) | state: in_target used '$(getk IN_TARGET_USED)'"; return 0; fi
        md=$(md5sum "$SETTINGS" 2>/dev/null | awk '{print $1}'); [ -n "$md" ] || md=unavailable
        raw=$(grep -m1 '^in_target=' "$SETTINGS" 2>/dev/null | tr -d '\r' | head -c 60)
        it=$(sed -n 's/^in_target=//p' "$SETTINGS" 2>/dev/null | head -n1 | tr -d ' \t\r\n' | tr A-Z a-z)
        im=$(sed -n 's/^in_monitor=//p' "$SETTINGS" 2>/dev/null | head -n1 | tr -d ' \t\r\n')
        if [ -n "$it" ]; then case "$it" in apps|m8|speaker) eff=$it ;; *) eff=apps ;; esac
        else case "$im" in 1) eff=speaker ;; *) eff=apps ;; esac; fi
        f=$(getk IN_TARGET_FORCED); u=$(getk IN_TARGET_USED)
        say "SETTINGS FILE: ${SETTINGS#$R} md5=$md line='${raw:-(no in_target line)}' -> settings give in_target=$eff | state: in_target used '${u:-none}' forced-by-M8-tool=${f:-0}"
    }
    read_settings() {
        RATE=48000; BITS=16; GAIN=100; INTARGET=apps; INDEFSRC=0
        local r b gn im ds it
        r=$(sed -n 's/^rate=//p' "$SETTINGS" 2>/dev/null | head -n1 | tr -cd '0-9')
        b=$(sed -n 's/^bits=//p' "$SETTINGS" 2>/dev/null | head -n1 | tr -cd '0-9')
        case "$r" in 44100|48000|96000) RATE=$r ;; "") ;; *) say "settings rate '$r' not allowed, using 48000" ;; esac
        case "$b" in 16|24|32) BITS=$b ;; "") ;; *) say "settings bits '$b' not allowed, using 16" ;; esac
        [ "$BITS" = 16 ] || say "WARNING: bits=$BITS is not the default 16 (24-bit support is untested, bead root-7ytoh.7); continuing"
        SSIZE=$((BITS / 8))
        gn=$(sed -n 's/^gain=//p' "$SETTINGS" 2>/dev/null | head -n1 | tr -cd '0-9')
        if [ -n "$gn" ]; then GAIN=$((10#$gn))
            if [ "$GAIN" -lt 100 ]; then say "settings gain '$gn' below 100, clamped to 100"; GAIN=100
            elif [ "$GAIN" -gt 150 ]; then say "settings gain '$gn' above 150, clamped to 150"; GAIN=150; fi
        fi
        it=$(sed -n 's/^in_target=//p' "$SETTINGS" 2>/dev/null | head -n1 | tr -d ' \t\r\n' | tr A-Z a-z)
        im=$(sed -n 's/^in_monitor=//p' "$SETTINGS" 2>/dev/null | head -n1 | tr -d ' \t\r\n')
        if [ -n "$it" ]; then
            case "$it" in apps|m8|speaker) INTARGET=$it ;; *) say "settings in_target '$it' not allowed (apps|m8|speaker), using apps" ;; esac
        elif [ -n "$im" ]; then
            case "$im" in 0) INTARGET=apps; say "legacy in_monitor=0 and no in_target: mapped to in_target=apps" ;;
                1) INTARGET=speaker; say "legacy in_monitor=1 and no in_target: mapped to in_target=speaker" ;;
                *) say "legacy in_monitor '$im' not allowed and no in_target: using in_target=apps" ;; esac
        fi
        if [ "$DIRN" = in ]; then
            settings_report
            if [ "$FORCE_M8" = 1 ]; then
                say "USB Audio IN ON (M8): in_target FORCED to m8 for this run (settings.txt gave '$INTARGET'; settings.txt is not changed)"
                INTARGET=m8
            elif [ "$(getk IN_TARGET_FORCED)" = 1 ]; then putk IN_TARGET_FORCED 0; fi   # a plain IN ON over an old forced state must not inherit the flag
        fi
        ds=$(sed -n 's/^in_default_source=//p' "$SETTINGS" 2>/dev/null | head -n1 | tr -cd '0-9')
        [ "$ds" = 1 ] && INDEFSRC=1
        say "settings: rate=$RATE bits=$BITS (ssize=$SSIZE) gain=$GAIN in_target=$INTARGET in_default_source=$INDEFSRC dir=$DIRN"
    }
    s_mkgadget() {
        failhook mkgadget && return 1
        read_settings
        UDC=$(ls "$UDCDIR" 2>/dev/null | head -n1)
        if [ -z "$UDC" ]; then
            local i=0; while [ $i -lt 5 ] && [ -z "$UDC" ]; do sleep 1; i=$((i+1)); UDC=$(ls "$UDCDIR" 2>/dev/null | head -n1); done
        fi
        [ -z "$UDC" ] && { say "!! no UDC in /sys/class/udc (phone plugged in? device role not active?)"; return 1; }
        putk UDC "$UDC"; say "UDC: $UDC"
        local f="$G/functions/uac2.0" c="$G/configs/c.1"
        run mkdir -p "$G" || return 1
        put 0x1d6b "$G/idVendor"; put 0x0101 "$G/idProduct"; put 0x0200 "$G/bcdUSB"
        run mkdir -p "$G/strings/0x409" || return 1
        local prod="Brick USB Audio"; [ "$DIRN" = in ] && prod="Brick USB Audio In"
        put Knulli "$G/strings/0x409/manufacturer"; put "$prod" "$G/strings/0x409/product"
        put "BRICK$(tr -cd 'A-Za-z0-9' < "$R/sys/firmware/devicetree/base/serial-number" 2>/dev/null | head -c 12)0001" "$G/strings/0x409/serialnumber"
        run mkdir -p "$c/strings/0x409" || return 1
        put "USB Audio" "$c/strings/0x409/configuration"
        put 0xc0 "$c/bmAttributes" || return 1
        put 2 "$c/MaxPower" || return 1
        run mkdir -p "$f" || return 1
        if [ "$DIRN" = in ]; then
            put 0 "$f/p_chmask" || return 1
            put 3 "$f/c_chmask" || return 1
            put "$RATE" "$f/c_srate" || return 1
            put "$SSIZE" "$f/c_ssize" || return 1
        else
            put 0 "$f/c_chmask" || return 1
            put 3 "$f/p_chmask" || return 1
            put "$RATE" "$f/p_srate" || return 1
            put "$SSIZE" "$f/p_ssize" || return 1
        fi
        run ln -s "$f" "$c/uac2.0" || return 1
        putk GADGET_CREATED 1
        return 0
    }
    cards() { sed -n 's/^ *\([0-9][0-9]*\) \[.*/\1/p' "$R/proc/asound/cards" 2>/dev/null | sort -n | tr '\n' ' '; }
    s_bind() {
        failhook bind && return 1
        CARDS_BEFORE=$(cards); say "ALSA cards before bind: $CARDS_BEFORE"; putk CARDS_BEFORE "$CARDS_BEFORE"
        local u; u=$(ls "$UDCDIR" 2>/dev/null | head -n1); [ -z "$u" ] && u=$(getk UDC)
        putk UDC "$u"; put "$u" "$G/UDC" || return 1
        return 0
    }
    s_card() {
        failhook card && return 1
        local i=0 c
        while [ $i -lt 5 ]; do
            for c in $(cards); do
                case " $CARDS_BEFORE" in *" $c "*) continue ;; esac
                if card_is_uac2 "$c"; then CARD=$c; else say "new ALSA card $c is not the UAC2 gadget, ignored"; fi
            done
            [ -n "$CARD" ] && break
            sleep 1; i=$((i+1))
        done
        [ -z "$CARD" ] && { say "!! no new UAC2 gadget card within 5 s"; run cat "$R/proc/asound/cards"; return 1; }
        local all; all=$(gadget_cards); set -- $all
        if [ $# -gt 1 ]; then say "!! ambiguous: $# UAC2 cards exist after bind ($all): cannot tell which is ours, refusing"; CARD=""; return 1; fi
        putk CARD "$CARD"; say "gadget ALSA card: $CARD (new after bind, id/entry says UAC2; cards before bind: $CARDS_BEFORE)"; return 0
    }
    default_source() { local d; d=$($TO pactl -s "$PULSE" get-default-source </dev/null 2>/dev/null | head -n1 | tr -d '\r\n')
        [ -z "$d" ] && d=$(pa info | sed -n 's/^Default Source: *//p' | head -n1 | tr -d '\r\n'); printf '%s' "$d"; }
    default_sink() { local d; d=$($TO pactl -s "$PULSE" get-default-sink </dev/null 2>/dev/null | head -n1 | tr -d '\r\n')
        [ -z "$d" ] && d=$(pa info | sed -n 's/^Default Sink: *//p' | head -n1 | tr -d '\r\n'); printf '%s' "$d"; }
    sinks() { pa list short sinks; }
    sources() { pa list short sources; }
    # volume helpers (read-only except the set_* calls). KIND = sinks|sources|sink-inputs
    vols() { say "--- volumes: $1 ---"; say "$($TO pactl -s "$PULSE" list "$1" </dev/null 2>&1 | grep -E '^(Sink|Source|Sink Input) #|^[[:space:]]*(Name|Mute|Volume|Owner Module):' | head -c 3000)"; }
    pct_of() { # pct_of sinks|sources NAME -> first channel volume percent
        $TO pactl -s "$PULSE" list "$1" </dev/null 2>/dev/null | awk -v n="$2" '/^(Sink|Source) #/{inb=0} /^[[:space:]]*Name:/{inb=($2==n)} inb && /^[[:space:]]*Volume:/{ if (match($0,/[0-9]+%/)) {print substr($0,RSTART,RLENGTH-1); exit} }'
    }
    si_of_module() { # sink-input id owned by module $1
        $TO pactl -s "$PULSE" list sink-inputs </dev/null 2>/dev/null | awk -v m="$1" '/^Sink Input #/{id=substr($3,2)} /^[[:space:]]*Owner Module:/{ if ($3==m) {print id; exit} }'
    }
    # OUT: gadget sink to $GAIN% (default 100) and unmuted, loopback sink-input 100%, internal monitor source 100% if it is not. The Brick's own sink is NOT touched.
    fix_gain_out() {
        local sink="$1" def="$2" lb="$3" pr si mp
        say "--- gain: volumes BEFORE (gadget sink $sink, loopback module $lb, monitor $def.monitor) ---"
        vols sinks; vols sink-inputs; vols sources
        pr=$(pct_of sinks "$sink"); putk PRIOR_GADGET_SINK_VOL "${pr:-unknown}"; say "prior gadget sink volume: ${pr:-unknown}%"
        say "gain setting: $GAIN% applied to $sink"
        run pactl -s "$PULSE" set-sink-volume "$sink" "$GAIN%"
        run pactl -s "$PULSE" set-sink-mute "$sink" 0
        si=$(si_of_module "$lb")
        if [ -n "$si" ]; then run pactl -s "$PULSE" set-sink-input-volume "$si" 100%; run pactl -s "$PULSE" set-sink-input-mute "$si" 0
        else say "loopback sink-input for module $lb not found, volume not touched"; fi
        mp=$(pct_of sources "$def.monitor")
        if [ -n "$mp" ] && [ "$mp" = 100 ]; then say "monitor source $def.monitor already 100%"
        else run pactl -s "$PULSE" set-source-volume "$def.monitor" 100%; fi
        say "--- gain: volumes AFTER ---"; vols sinks; vols sink-inputs; vols sources
    }
    # IN ON read-only logging (bounded): what ALSA/PipeWire expose, and what CCT has saved. Never modifies CCT files.
    in_diag() {
        say "--- IN diagnostics (read-only) ---"
        evcmd "arecord -L" 4000 arecord -L
        evcmd "aplay -L" 4000 aplay -L
        evcmd "pactl list short sources" 4000 pactl -s "$PULSE" list short sources
        ev "/proc/asound/cards" "$R/proc/asound/cards" 2000
        evcmd "alsa conf.d pipewire" 2000 bash -c 'cat "$1"/etc/alsa/conf.d/*pipewire* 2>/dev/null' _ "$R"
        local d found=0 out
        for d in "$R/userdata/roms/ports/choochootracker/conf/.choochootracker" "$R/userdata/system/.choochootracker"; do
            if [ -d "$d" ]; then
                found=1
                out=$($TO grep -r -I -s -i -E 'audioinput|audioin|inputdevice|outputdevice|audiooutput' "$d" </dev/null 2>&1 | head -c 4000)
                say "--- CCT audio settings under ${d#$R} ---"; say "${out:-(no matching lines)}"
            else say "--- CCT settings dir ${d#$R}: not found ---"; fi
        done
        [ $found = 1 ] || say "CCT saved audio settings: not found"
        say "--- IN diagnostics done ---"
    }
    # IN: the phone's audio shows up as a capture source; optionally loop it to the default sink so the Brick plays it
    # OUT/IN ON: wireplumber may make the new USB node the default sink; the Brick speaker must stay the default.
    # guard_default_sink TAG PRIOR GADGETSINK LOOPBACK_ID: log, restore the default sink, move stray sink-inputs off the gadget sink (our loopback stays).
    guard_default_sink() {
        local tag="$1" prior="$2" gsink="$3" lbid="$4" cur gi lsi sid
        cur=$(default_sink); say "default sink [$tag]: '$cur' (prior '$prior')"
        if [ -n "$prior" ] && [ -n "$cur" ] && [ "$cur" != "$prior" ]; then
            say "!! default sink changed to '$cur' (wireplumber auto-switch?), restoring '$prior'"
            run pactl -s "$PULSE" set-default-sink "$prior"
            say "default sink now: '$(default_sink)' (wanted '$prior')"
        fi
        [ -n "$gsink" ] || return 0
        [ -n "$prior" ] || { say "no prior default sink known: not moving any sink-input"; return 0; }
        gi=$(sinks | awk -v n="$gsink" '$2==n{print $1; exit}')
        [ -n "$gi" ] || { say "gadget sink index for '$gsink' not found, no sink-inputs moved"; return 0; }
        lsi=""; [ -n "$lbid" ] && lsi=$(si_of_module "$lbid")
        for sid in $(pa list short sink-inputs | awk -v g="$gi" -v l="$lsi" '$2==g && $1!=l{print $1}'); do
            say "moving sink-input $sid from the gadget sink back to '$prior'"
            run pactl -s "$PULSE" move-sink-input "$sid" "$prior"
        done
    }
    # Read-only: what Knulli thinks the Audio Profile / device are, and each pactl card's active profile (evidence for the "Audio Profile must be set to UAC2_GADGET" report).
    audio_diag() {
        say "--- audio profile diag (read-only) ---"
        say "knulli audio.profile='$($TO knulli-settings-get audio.profile </dev/null 2>/dev/null | head -c 120 | tr -d '\r\n')' audio.device='$($TO knulli-settings-get audio.device </dev/null 2>/dev/null | head -c 120 | tr -d '\r\n')'"
        evcmd "pactl list cards short" 2000 pactl -s "$PULSE" list short cards
        say "$($TO pactl -s "$PULSE" list cards </dev/null 2>&1 | grep -E '^Card #|^[[:space:]]*(Name|Active Profile):' | head -c 2500)"
        say "default sink '$(default_sink)' default source '$(default_source)'"
    }
    # find_m8_sink: PipeWire sink whose name starts with alsa_output.usb-Dirtywave_M8 (analog-stereo preferred). Read-only.
    find_m8_sink() { local l p; l=$(pa list short sinks | awk '{print $2}' | grep -E '^alsa_output\.usb-Dirtywave_M8' | grep -v -E '\.monitor$')
        p=$(printf '%s\n' "$l" | grep -E 'analog-stereo' | head -n1); [ -z "$p" ] && p=$(printf '%s\n' "$l" | head -n1); printf '%s' "$p"; }
    # m8 path logging helpers (read-only, bounded). pa_state KIND NAME: 5th tab field of `pactl list short sinks|sources` (RUNNING/IDLE/SUSPENDED).
    pa_state() { local v; v=$(pa list short "$1" | awk -F'\t' -v n="$2" '$2==n{print $5; exit}' | tr -d '\r\n'); printf '%s' "${v:-unknown}"; }
    # m8_snap LABEL: all sinks and sources (short, name/state only)
    m8_snap() { say "--- m8 $1: sinks / sources ---"
        say "sinks: $(pa list short sinks | awk -F'\t' '{printf "%s[%s] ", $2, $5}' | head -c 1200)"
        say "sources: $(pa list short sources | awk -F'\t' '{printf "%s[%s] ", $2, $5}' | head -c 1200)"; }
    # m8_flow SRC SINK: 3 samples 2 s apart of the M8 sink and gadget source state; if the sink is SUSPENDED after the loopback loaded, suspend-sink 0 once.
    m8_flow() { local src="$1" ms="$2" n st
        say "--- m8 flow check: is audio reaching the M8 sink? ---"
        st=$(pa_state sinks "$ms")
        if [ "$st" = SUSPENDED ]; then say "M8 sink '$ms' is SUSPENDED after loopback load: running suspend-sink 0 once"
            run pactl -s "$PULSE" suspend-sink "$ms" 0; say "M8 sink state after suspend-sink 0: $(pa_state sinks "$ms")"; fi
        for n in 1 2 3; do
            say "[m8 sample $n/3 t+$((SECONDS - START))s] M8 sink '$ms' state=$(pa_state sinks "$ms"); gadget source '$src' state=$(pa_state sources "$src")"
            [ $n -lt 3 ] && { [ $((SECONDS - START)) -lt 22 ] && sleep 2 || { say "m8 sampling cut short (time budget)"; break; }; }
        done; }
    # gadget_card_name CARD: pactl card name of the gadget card (platform_snd_uac2 + sound_card<CARD>; else the only uac2 card)
    gadget_card_name() { local c="$1" n all
        all=$(pa list short cards | awk '{print $2}' | grep -E 'snd_uac2')
        n=$(printf '%s\n' "$all" | grep -E "sound_card${c}([^0-9]|\$)" | head -n1)
        [ -z "$n" ] && [ "$(printf '%s\n' "$all" | grep -c .)" = 1 ] && n="$all"
        printf '%s' "$n"; }
    card_profile() { $TO pactl -s "$PULSE" list cards </dev/null 2>/dev/null | awk -v n="$1" '/^Card #/{inb=0} /^[[:space:]]*Name:/{inb=($2==n)} inb && /^[[:space:]]*Active Profile:/{sub(/^[[:space:]]*Active Profile:[[:space:]]*/,""); print; exit}'; }
    # in_apps_release SRC: apps mode. Suspend the gadget source so PipeWire lets go of the PCM, verify it is closed (5 s), else try card profile off.
    in_apps_release() { local src="$1" i=0 open cname prof
        putk IN_TARGET_USED apps
        say "in_target=apps: no loopback, default source not changed; asking PipeWire to release the gadget PCM"
        run pactl -s "$PULSE" suspend-source "$src" 1
        while :; do open=$(pcm_open_list "$CARD"); [ -z "$open" ] && break; [ $i -ge 5 ] && break; sleep 1; i=$((i + 1)); done
        if [ -z "$open" ]; then say "gadget PCM closed (card $CARD, after ${i}s): apps can open it"; putk IN_SUSPENDED 1
        else
            say "!! PipeWire still holds the gadget PCM after suspend-source ($open): trying card profile off"
            cname=$(gadget_card_name "$CARD")
            if [ -z "$cname" ]; then say "!! no pactl card found for the gadget (card $CARD): cannot set profile off"
            else prof=$(card_profile "$cname"); putk IN_CARD_NAME "$cname"; putk IN_CARD_PRIOR_PROFILE "${prof:-unknown}"
                say "gadget card '$cname' active profile was '${prof:-unknown}'"
                run pactl -s "$PULSE" set-card-profile "$cname" off; putk IN_CARD_PROFILE_OFF 1
                i=0; while :; do open=$(pcm_open_list "$CARD"); [ -z "$open" ] && break; [ $i -ge 5 ] && break; sleep 1; i=$((i + 1)); done
                if [ -z "$open" ]; then say "gadget PCM closed after profile off (after ${i}s)"
                else say "!! gadget PCM STILL open after profile off: $open (holders: $(holders "$R"/dev/snd/pcmC[0-9]*D*))"; fi
            fi
        fi
        say "IN ready for apps: pick 'UAC2_Gadget' as the audio input in CCT/M8"
        return 0; }
    # in_restore_profile: undo a card-profile-off we did (only if that exact card still exists)
    in_restore_profile() { local cn pp; [ "$(getk IN_CARD_PROFILE_OFF)" = 1 ] || return 0
        cn=$(getk IN_CARD_NAME); pp=$(getk IN_CARD_PRIOR_PROFILE)
        if [ -n "$cn" ] && is_gadget_name "$cn" && pa list short cards | awk '{print $2}' | grep -qx "$cn"; then
            if [ -n "$pp" ] && [ "$pp" != unknown ]; then run pactl -s "$PULSE" set-card-profile "$cn" "$pp"; else say "prior profile of '$cn' unknown, not restored"; fi
        else say "gadget card '${cn:-?}' no longer present (or not a gadget card): profile not restored"; fi; }
    s_route_in() {
        failhook route && return 1
        local def src i=0 out id
        def=$(getk PRIOR_DEFAULT_SINK)
        [ -z "$def" ] && { say "!! no default sink recorded (pulse unreachable?)"; return 1; }
        while [ $i -lt 5 ]; do
            src=$(gadget_node sources "$CARD")
            [ -n "$src" ] && break; sleep 1; i=$((i+1)); done
        if [ -z "$src" ]; then
            say "no PipeWire source with platform_snd_uac2 + sound_card$CARD; loading module-alsa-source device=hw:$CARD (verified UAC2 card)"
            out=$($TO pactl -s "$PULSE" load-module module-alsa-source device="hw:$CARD" source_name=brick_uac2_in </dev/null 2>&1 | head -c 200); say "$out"
            id=$(printf '%s' "$out" | tr -cd '0-9')
            [ -z "$id" ] && return 1
            putk ALSASINK_ID "$id"; src=brick_uac2_in
        fi
        log_rejects sources "$src" "$CARD"
        { is_gadget_name "$src" || [ "$src" = "$(gadget_node sources "$CARD")" ]; } || { say "!! cannot positively identify the gadget source ('$src'): refusing"; return 1; }
        putk GADGET_SOURCE "$src"
        say "GADGET SOURCE (pick this in CCT/M8 as the input): $src"
        run pactl -s "$PULSE" set-source-volume "$src" 100%; run pactl -s "$PULSE" set-source-mute "$src" 0
        if [ "$INDEFSRC" = 1 ]; then
            local pds; pds=$(default_source); say "prior default source: '$pds'"
            if [ -z "$pds" ]; then say "no prior default source readable, will not be able to restore it"
            elif [ "$pds" = "$src" ]; then say "default source is already the gadget source, nothing to record"
            else putk PRIOR_DEFAULT_SOURCE "$pds"; fi
            run pactl -s "$PULSE" set-default-source "$src"
            say "default source now: '$(default_source)' (wanted '$src')"
        else say "in_default_source=0: default source left alone"; fi
        case "$INTARGET" in
            apps) in_apps_release "$src" || return 1 ;;
            m8|speaker)
                local tsink="$def" mrate
                if [ "$INTARGET" = m8 ]; then
                    tsink=$(find_m8_sink)
                    if [ -z "$tsink" ]; then say "!! M8 sink not found, falling back to speaker"; INTARGET=speaker; tsink="$def"
                    else mrate=$(pa list short sinks | awk -F'\t' -v n="$tsink" '$2==n{print $4; exit}')
                        say "in_target=m8: M8 sink '$tsink' (sample spec '${mrate:-unknown}'; M8 is 44100 Hz, gadget runs at $RATE Hz: PipeWire resamples)"; fi
                fi
                putk IN_TARGET_USED "$INTARGET"; [ "$FORCE_M8" = 1 ] && putk IN_TARGET_FORCED 1
                say "in_target=$INTARGET: looping $src to $tsink"
                [ "$INTARGET" = m8 ] && m8_snap "BEFORE loopback"
                out=$($TO pactl -s "$PULSE" load-module module-loopback source="$src" sink="$tsink" latency_msec=40 </dev/null 2>&1 | head -c 200); say "load-module loopback -> $out"
                id=$(printf '%s' "$out" | tr -cd '0-9')
                [ -z "$id" ] && return 1
                putk LOOPBACK_ID "$id"
                if [ "$INTARGET" = m8 ]; then
                    say "m8 loopback module id: $id; M8 sink spec '${mrate:-unknown}'"
                    run pactl -s "$PULSE" list short sink-inputs
                    m8_flow "$src" "$tsink"; m8_snap "AFTER loopback"
                fi ;;
        esac
        guard_default_sink "IN ON final" "$def" "" ""
        in_diag
        say "--- source-outputs at the end of IN ON (who has opened a capture stream) ---"
        run pactl -s "$PULSE" list short source-outputs
        say "--- IN ON final state ($INTARGET) --- default source '$(default_source)' default sink '$(default_sink)' otg_role='$(otg_role)'"
        say "/proc/asound/cards: $(head -c 1500 "$R/proc/asound/cards" 2>/dev/null | tr '\n' '|')"
        return 0
    }
    s_route() {
        [ "$DIRN" = in ] && { s_route_in; return $?; }
        failhook route && return 1
        local def sink i=0 out id
        def=$(getk PRIOR_DEFAULT_SINK)
        [ -z "$def" ] && { say "!! no default sink recorded (pulse unreachable?)"; return 1; }
        say "--- audio profile BEFORE routing OUT ---"; audio_diag
        while [ $i -lt 5 ]; do
            sink=$(gadget_node sinks "$CARD")
            [ -n "$sink" ] && break; sleep 1; i=$((i+1)); done
        if [ -z "$sink" ]; then
            say "no PipeWire sink with platform_snd_uac2 + sound_card$CARD; loading module-alsa-sink device=hw:$CARD (verified UAC2 card)"
            out=$($TO pactl -s "$PULSE" load-module module-alsa-sink device="hw:$CARD" sink_name=brick_uac2 </dev/null 2>&1 | head -c 200); say "$out"
            id=$(printf '%s' "$out" | tr -cd '0-9')
            [ -z "$id" ] && return 1
            putk ALSASINK_ID "$id"; sink=brick_uac2
        fi
        log_rejects sinks "$sink" "$CARD"
        { is_gadget_name "$sink" || [ "$sink" = "$(gadget_node sinks "$CARD")" ]; } || { say "!! cannot positively identify the gadget sink ('$sink'): refusing"; return 1; }
        say "gadget sink: $sink (ALSA card $CARD); source: $def.monitor"
        guard_default_sink "gadget sink appeared" "$def" "$sink" ""
        out=$($TO pactl -s "$PULSE" load-module module-loopback source="$def.monitor" sink="$sink" latency_msec=40 </dev/null 2>&1 | head -c 200); say "load-module loopback -> $out"
        id=$(printf '%s' "$out" | tr -cd '0-9')
        [ -z "$id" ] && return 1
        putk LOOPBACK_ID "$id"; putk GADGET_SINK "$sink"
        fix_gain_out "$sink" "$def" "$id"
        sleep 1   # give wireplumber a moment to react to the new sink and the loopback
        guard_default_sink "after loopback" "$def" "$sink" "$id"
        say "--- sinks / sink-inputs after ---"; run pactl -s "$PULSE" list short sinks; run pactl -s "$PULSE" list short sink-inputs
        say "--- audio profile AFTER routing OUT ---"; audio_diag
        return 0
    }
    # ---------------- read-only evidence block (ON after bind, and the Status tool) ----------------
    evok() { [ $((SECONDS - START)) -lt $((WD - 8)) ]; }
    ev() { # ev LABEL FILE [MAXCHARS]: one bounded file read
        evok || { say "--- $1: skipped (time) ---"; return 0; }
        local out; out=$($TO cat "$2" </dev/null 2>&1 | head -c "${3:-4000}"); say "--- $1 ---"; say "$out"
    }
    evcmd() { # evcmd LABEL MAXCHARS CMD...
        evok || { say "--- $1: skipped (time) ---"; return 0; }
        local l="$1" m="$2" out; shift 2
        out=$($TO "$@" </dev/null 2>&1 | head -c "$m"); say "--- $l ---"; say "$out"
    }
    evidence() {
        say "=== EVIDENCE BLOCK $(ts) ==="
        local d f n=0 buf="" w DM total
        for d in "$R"/sys/class/power_supply/*/; do [ -d "$d" ] || continue
            for f in "$d"*; do [ -f "$f" ] || continue
                n=$((n + 1)); [ $n -gt 150 ] && break 2
                buf="$buf$(basename "$d")/$(basename "$f") = $($TO cat "$f" </dev/null 2>&1 | head -c 300 | tr '\n' ' ')
"
            done; done
        say "--- power_supply (all files, $n read) ---"; say "$buf"
        if evok; then
            DM=$(getk DMESG_START); total=$($TO dmesg </dev/null 2>/dev/null | wc -l)
            if [ -n "$DM" ] && [ "$total" -gt "$DM" ] 2>/dev/null; then
                say "--- dmesg lines newer than marker (marker=$DM, now=$total), cap 20000 chars ---"
                say "$($TO8 dmesg </dev/null 2>/dev/null | tail -n +$((DM + 1)) | head -c 20000)"
            else
                say "--- dmesg: no usable marker or no new lines (marker='$DM', now=$total), last 150 lines ---"
                say "$($TO8 dmesg </dev/null 2>/dev/null | tail -n 150 | head -c 20000)"
            fi
        fi
        if ! grep -q ' debugfs ' "$R/proc/mounts" 2>/dev/null && [ ! -e "$R/sys/kernel/debug/gpio" ]; then
            say "debugfs not mounted, mounting (allowed)"; run mount -t debugfs none "$R/sys/kernel/debug"
        fi
        ev "debugfs gpio" "$R/sys/kernel/debug/gpio" 12000
        say "--- gpio highlight PH8 / PH12 / PH13 / gpio 232 236 237 ---"
        say "$($TO grep -n -E 'PH(8|12|13)([^0-9]|$)|gpio-(232|236|237)([^0-9]|$)' "$R/sys/kernel/debug/gpio" </dev/null 2>&1 | head -c 2000)"
        if [ -r "$R/sys/kernel/debug/regulator/regulator_summary" ]; then ev "regulator_summary" "$R/sys/kernel/debug/regulator/regulator_summary" 8000
        else
            buf=""
            for d in "$R"/sys/class/regulator/*/; do [ -d "$d" ] || continue
                buf="$buf$(basename "$d") name=$($TO cat "$d/name" 2>&1 | head -c 60) state=$($TO cat "$d/state" 2>&1 | head -c 20) uV=$($TO cat "$d/microvolts" 2>&1 | head -c 20)
"; done
            say "--- regulators (sysfs) ---"; say "$buf"
        fi
        evcmd "interrupts (usb otg udc ehci ohci axp)" 3000 grep -i -E 'usb|otg|udc|ehci|ohci|axp' "$R/proc/interrupts"
        for w in "$R"/sys/kernel/debug/regmap/*axp*/registers "$R"/sys/kernel/debug/regmap/*0034*/registers; do
            [ -r "$w" ] || continue
            case " $SEENREG " in *" $w "*) continue ;; esac; SEENREG="$SEENREG $w"
            ev "regmap ${w#$R/sys/kernel/debug/regmap/} (read only)" "$w" 8000
        done
        evcmd "ls typec usb_role" 2000 ls "$R/sys/class/typec" "$R/sys/class/usb_role"
        say "--- otg_role: $(otg_role) ---"
        say "=== END EVIDENCE BLOCK ==="
    }
    # ---------------- M8 feed check (read-only, bounded, cheap): is our loopback still feeding the M8 sink, and is anything else holding / detaching the M8? ----------------
    rd() { local x; read -r x < "$1" 2>/dev/null; printf '%s' "$x"; }
    # si_info MODULE: "sink-input-id|sink-index|corked|mute|vol%" of the sink-input owned by module MODULE (empty if none)
    si_info() { $TO pactl -s "$PULSE" list sink-inputs </dev/null 2>/dev/null | awk -v m="$1" 'function out(){ if (id != "" && om == m && !done) { print id "|" sk "|" co "|" mu "|" vo; done = 1 } }
        /^Sink Input #/{ out(); id=substr($3,2); om=""; sk=""; co=""; mu=""; vo=""; next }
        /^[[:space:]]*Owner Module:/{ om=$3 } /^[[:space:]]*Sink:/{ sk=$2 } /^[[:space:]]*Corked:/{ co=$2 } /^[[:space:]]*Mute:/{ mu=$2 }
        /^[[:space:]]*Volume:/{ if (vo == "" && match($0, /[0-9]+%/)) vo=substr($0, RSTART, RLENGTH) }
        END{ out() }'; }
    # m8_card SINK: ALSA card number of the M8 (sink property alsa.card, else the /proc/asound/cards entry that says Dirtywave / [M8 ], never a UAC2 gadget)
    m8_card() { local n c
        [ -n "$1" ] && n=$($TO pactl -s "$PULSE" list sinks </dev/null 2>/dev/null | awk -v m="$1" '/^Sink #/{inb=0} /^[[:space:]]*Name:/{inb=($2==m)} inb && /alsa\.card = /{gsub(/[^0-9]/,"",$3); print $3; exit}')
        if [ -z "$n" ]; then
            for c in $(awk '/^ *[0-9]+ \[/{c=$1} tolower($0) ~ /dirtywave|\[m8 /{ if (c != "") print c }' "$R/proc/asound/cards" 2>/dev/null | sort -un); do card_is_uac2 "$c" || { n=$c; break; }; done
        fi; printf '%s' "$n"; }
    m8c_pids() { if command -v pgrep >/dev/null 2>&1; then $TO pgrep -x m8c </dev/null 2>/dev/null | tr '\n' ' '; else ps 2>/dev/null | awk '/[m]8c/{print $1}' | tr '\n' ' '; fi; }
    # m8_feed_check LABEL: logs everything; sets FEED_PROBLEMS (text, empty = none), FEED_LB_OK (1 = our loopback is loaded AND its sink-input is on the M8 sink), FEED_MS (M8 sink name)
    m8_feed_check() { local lbl="$1" ms st sidx lbid lbmod si sinfo sk co mu vo mc pst op oc d m i drv cls pids p f nsi
        FEED_PROBLEMS=""; FEED_LB_OK=0; FEED_MS=""
        say "--- M8 feed check ($lbl) ---"
        ms=$(find_m8_sink); FEED_MS="$ms"
        if [ -z "$ms" ]; then say "M8F sink: NOT PRESENT (no alsa_output.usb-Dirtywave_M8* sink in PipeWire)"; FEED_PROBLEMS="M8 sink missing from PipeWire;"
        else st=$(pa_state sinks "$ms"); sidx=$(pa list short sinks | awk -F'\t' -v n="$ms" '$2==n{print $1; exit}')
            say "M8F sink: '$ms' index=${sidx:-?} state=$st"; fi
        lbid=$(getk LOOPBACK_ID)
        if [ "$2" = info ]; then say "M8F our loopback: not used in this mode (apps mode has no phone-to-M8 loopback)"
        elif [ -z "$lbid" ]; then say "M8F our loopback: no LOOPBACK_ID in the state file"; FEED_PROBLEMS="$FEED_PROBLEMS no loopback recorded in state;"
        else lbmod=$(pa list short modules | awk -F'\t' -v i="$lbid" '$1==i && $2=="module-loopback"{print $0; exit}')
            if [ -z "$lbmod" ]; then say "M8F our loopback: module $lbid NOT loaded"; FEED_PROBLEMS="$FEED_PROBLEMS loopback module $lbid not loaded;"
            else say "M8F our loopback: module $lbid loaded: $(printf '%s' "$lbmod" | tr '\t' ' ' | head -c 200)"
                sinfo=$(si_info "$lbid")
                if [ -z "$sinfo" ]; then say "M8F loopback sink-input: NONE for module $lbid"; FEED_PROBLEMS="$FEED_PROBLEMS loopback has no sink-input;"
                else IFS='|' read -r si sk co mu vo <<EOF2
$sinfo
EOF2
                    say "M8F loopback sink-input #$si: on sink index '$sk' (M8 sink index '${sidx:-?}') corked=$co mute=$mu volume=$vo"
                    if [ -n "$sidx" ] && [ "$sk" = "$sidx" ]; then FEED_LB_OK=1; else FEED_PROBLEMS="$FEED_PROBLEMS loopback sink-input is not on the M8 sink (sink '$sk');"; fi
                    [ "$co" = yes ] && FEED_PROBLEMS="$FEED_PROBLEMS loopback sink-input corked;"
                    [ "$mu" = yes ] && FEED_PROBLEMS="$FEED_PROBLEMS loopback sink-input muted;"
                fi; fi; fi
        say "M8F all sink-inputs (short): $(pa list short sink-inputs | tr '\t' ' ' | tr '\n' '|' | head -c 600)"
        mc=$(m8_card "$ms")
        if [ -z "$mc" ]; then say "M8F M8 ALSA card: not found"
        else say "M8F M8 ALSA card: $mc"
            f="$R/proc/asound/card$mc/pcm0p/sub0/status"
            if [ -r "$f" ]; then pst=$(head -c 400 "$f" 2>/dev/null | tr '\n' ' '); say "M8F pcm0p/sub0/status: $pst"
                op=$(sed -n 's/^owner_pid *: *\([0-9][0-9]*\).*/\1/p' "$f" 2>/dev/null | head -n1)
                if [ -n "$op" ]; then oc=$(rd "$R/proc/$op/comm"); say "M8F playback PCM owner_pid=$op comm='${oc:-unknown}'"
                    case "$oc" in pipewire*|wireplumber*|pulse*|"") ;; *) [ "$2" = info ] || FEED_PROBLEMS="$FEED_PROBLEMS M8 playback PCM held by '$oc' pid $op (not PipeWire);" ;; esac
                fi
            else say "M8F pcm0p/sub0/status: not readable"; fi
            say "M8F fuser -v pcmC${mc}D0p: $(holders "$R/dev/snd/pcmC${mc}D0p")"
        fi
        # sysfs: the M8 usb device and the driver bound to each interface (snd-usb-audio = kernel audio; none = detached, e.g. libusb)
        nsi=0
        for d in "$R"/sys/bus/usb/devices/*; do case "$d" in *:*) continue ;; esac; [ -d "$d" ] || continue
            m="$(rd "$d/manufacturer") $(rd "$d/product")"; m=$(printf '%s' "$m" | tr 'A-Z' 'a-z')
            case "$m" in *dirtywave*|*" m8") ;; *) continue ;; esac
            nsi=$((nsi + 1)); say "M8F usb device $(basename "$d"): $(rd "$d/idVendor"):$(rd "$d/idProduct") '$(rd "$d/manufacturer")' '$(rd "$d/product")' speed=$(rd "$d/speed")"
            for i in "$d":*; do [ -d "$i" ] || continue
                cls=$(rd "$i/bInterfaceClass"); if [ -L "$i/driver" ]; then drv=$(basename "$(readlink "$i/driver" 2>/dev/null)"); else drv=none; fi
                say "M8F   interface $(basename "$i") class=$cls subclass=$(rd "$i/bInterfaceSubClass") driver=$drv"
                if [ "$cls" = 01 ]; then case "$drv" in snd-usb-audio) ;; none) FEED_PROBLEMS="$FEED_PROBLEMS M8 audio interface $(basename "$i") has NO kernel driver (detached: libusb/m8c?);" ;; *) FEED_PROBLEMS="$FEED_PROBLEMS M8 audio interface $(basename "$i") bound to '$drv' not snd-usb-audio;" ;; esac; fi
            done; done
        [ $nsi = 0 ] && { say "M8F usb: no M8 usb device found in sysfs"; FEED_PROBLEMS="$FEED_PROBLEMS M8 not in sysfs usb devices;"; }
        pids=$(m8c_pids)
        if [ -z "$pids" ]; then say "M8F m8c: not running"
        else say "M8F m8c: running, pid(s) $pids"
            for p in $pids; do say "M8F   m8c pid $p fds on snd/usb: $(ls -l "$R/proc/$p/fd" 2>/dev/null | grep -E 'snd|bus/usb' | sed 's/.* [0-9][0-9]* //' | tr '\n' ' ' | head -c 400)"; done; fi
        if [ "$2" = info ]; then say "M8F (details only, no verdict in this mode: see the VERDICT lines at the end of Status)"; return 0; fi
        say "M8F VERDICT ($lbl): ${FEED_PROBLEMS:-no problem found: loopback loaded, sink-input on the M8 sink, M8 audio bound to its kernel driver}"
    }
    emit() { say "$@"; }
    # speaker_check LABEL: READ-ONLY (round 15). Records where the M8's sound goes: M8 sink + Brick speaker sink state, every sink-input (which sink, corked, mute, volume), streams reading the M8 source, PipeWire links. Changes nothing. Every command is bounded by $TO.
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
    # do_relink: USB Audio M8 Relink. Only in IN + m8 mode. Rebuilds OUR loopback (gadget source -> M8 sink) if it is gone or not on the M8 sink. Never touches the M8 serial device, m8c, or any non-M8 sink.
    do_relink() {
        say "=== M8 RELINK $(ts) ==="
        local dd itu src c gn ms oldid out id lm
        dd=$(getk DIRECTION); itu=$(getk IN_TARGET_USED)
        if [ ! -r "$STATE" ] || [ "$dd" != in ] || [ "$itu" != m8 ]; then
            settings_report
            say "REFUSED: needs IN ON with in_target=m8 (state: direction '${dd:-none}', in_target used '${itu:-none}'). To test m8 mode run USB Audio IN ON (M8) (forces m8, ignores settings.txt), or set in_target=m8 in settings.txt and run USB Audio IN ON. Nothing changed."; return 0; fi
        src=""; for c in $(gadget_cards); do gn=$(gadget_node sources "$c"); [ -n "$gn" ] && { src="$gn"; break; }; done
        if [ -z "$src" ]; then gn=$(getk GADGET_SOURCE); is_gadget_name "$gn" && pa list short sources | awk '{print $2}' | grep -qx "$gn" && src="$gn"; fi
        if [ -z "$src" ]; then say "REFUSED: gadget source not found (UAC2 card/source missing). Nothing changed."; return 0; fi
        is_gadget_name "$src" || [ "$src" = "$(gadget_node sources "$(gadget_cards | awk '{print $1}')")" ] || { say "REFUSED: cannot positively identify the gadget source ('$src'). Nothing changed."; return 0; }
        say "gadget source: $src"
        m8_feed_check "before"
        ms="$FEED_MS"
        if [ -z "$ms" ]; then say "REFUSED: M8 sink not present, cannot relink (is the M8 plugged in and its PipeWire card active?). Nothing changed."; return 0; fi
        if [ "$FEED_LB_OK" = 1 ]; then say "loopback is healthy (loaded, sink-input on the M8 sink): nothing to rebuild"
        else
            oldid=$(getk LOOPBACK_ID)
            if [ -n "$oldid" ] && pa list short modules | awk -F'\t' -v i="$oldid" '$1==i && $2=="module-loopback"{f=1} END{exit !f}'; then
                say "unloading our old loopback module $oldid (module-loopback, id from our state file)"; run pactl -s "$PULSE" unload-module "$oldid"
            else say "our old loopback module '${oldid:-none}' is not loaded: nothing to unload"; fi
            say "loading a fresh loopback: $src -> $ms"
            out=$($TO pactl -s "$PULSE" load-module module-loopback source="$src" sink="$ms" latency_msec=40 </dev/null 2>&1 | head -c 200); say "load-module loopback -> $out"
            id=$(printf '%s' "$out" | tr -cd '0-9')
            if [ -n "$id" ]; then putk LOOPBACK_ID "$id"; say "state: LOOPBACK_ID=$id"; else say "!! loopback load failed"; fi
            sleep 1
        fi
        if [ "$(pa_state sinks "$ms")" = SUSPENDED ]; then say "M8 sink '$ms' is SUSPENDED: suspend-sink 0"; run pactl -s "$PULSE" suspend-sink "$ms" 0; fi
        m8_feed_check "after"
        say "RELINK RESULT: ${FEED_PROBLEMS:-feed looks healthy}"
        return 0
    }
    udc_line() { local s sp; s=$(cat "$UDCDIR"/*/state 2>/dev/null | head -n 3 | tr '\n' ' '); sp=$(cat "$UDCDIR"/*/current_speed 2>/dev/null | head -n 3 | tr '\n' ' '); printf 'udc=%s speed=%s' "$s" "$sp"; }
    # status_verdict DIRECTION: the plain-language summary at the end of Status (round 15). Mode-aware. Read-only. In the dormant in_target=m8 mode the old M8F VERDICT above is the verdict.
    status_verdict() { local dd="$1" itu card st open lab m8s m8p
        itu=$(getk IN_TARGET_USED); card=$(getk CARD); st=$(cat "$UDCDIR"/*/state 2>/dev/null | head -n 1)
        say "--- summary ---"
        if [ -r "$STATE" ] && [ -d "$G" ] && udc_bound "$G"; then
            if [ "$dd" = in ]; then
                case "$itu" in apps|"") lab="apps mode" ;; speaker) lab="speaker mode: phone audio is also played on the Brick speaker" ;; m8) lab="m8 mode (old test mode)" ;; *) lab="in_target=$itu" ;; esac
                say "VERDICT: USB Audio IN is ON ($lab). The gadget is bound (ALSA card ${card:-?}, UAC2Gadget). Direction: phone audio comes INTO the Brick."
            else say "VERDICT: USB Audio OUT is ON. The gadget is bound (ALSA card ${card:-?}, UAC2Gadget). Direction: Brick sound goes OUT to the phone or Mac."; fi
            case "$st" in *configured*) say "VERDICT: Phone or Mac: connected, it has picked up the gadget (UDC state: $st)." ;; *) say "VERDICT: Phone or Mac: not connected yet, or not picking up the gadget (UDC state: ${st:-unknown}). Use the BOTTOM port." ;; esac
            if [ "$dd" = in ]; then
                open=$(pcm_open_list $(gadget_cards))
                if [ -z "$open" ]; then say "VERDICT: Gadget audio device: free for apps (CCT, the M8 app can open it)."
                else say "VERDICT: Gadget audio device: in use right now ($open). Normal while an app records from the phone. If IN OFF refuses, close that app first."; fi
            fi
        elif [ -r "$STATE" ] || [ -d "$G" ]; then
            say "VERDICT: USB Audio is half on: the gadget or the state file is left over but it is not bound. Run USB Audio OUT OFF (or IN OFF) to clean up."
        else say "VERDICT: USB Audio is OFF. No gadget is bound. Run USB Audio OUT ON or USB Audio IN ON to start."; fi
        m8s=$(find_m8_sink); m8p=$(m8c_pids)
        say "VERDICT: M8: $([ -n "$m8s" ] && echo "audio device found" || echo "audio device not found"); m8c app: $([ -n "$m8p" ] && echo "running" || echo "not running")."
        if [ $((SECONDS - START)) -lt $((WD - 15)) ]; then speaker_check "Status"; say "VERDICT: $SPK_VERDICT"
        else say "VERDICT: M8 speaker check skipped (Status was running out of time)."; fi
        say "VERDICT: Status is read-only. It changed nothing."
    }
    do_status() {
        say "=== STATUS (read-only) $(ts) ==="
        say "$(udc_line) otg_role=$(otg_role)"
        say "usb_f_uac2 loaded: $(grep -c '^usb_f_uac2 ' "$R/proc/modules" 2>/dev/null)"
        local dd pm cm; dd=$(getk DIRECTION); [ -r "$STATE" ] && [ -z "$dd" ] && dd=out
        pm=$(tr -d '\n' < "$G/functions/uac2.0/p_chmask" 2>/dev/null); cm=$(tr -d '\n' < "$G/functions/uac2.0/c_chmask" 2>/dev/null)
        if [ -r "$STATE" ] && [ -d "$G" ]; then
            case "$dd" in in) say "ACTIVE DIRECTION: IN (phone -> Brick; source $(getk GADGET_SOURCE)) [p_chmask=$pm c_chmask=$cm]" ;; *) say "ACTIVE DIRECTION: OUT (Brick -> phone; sink $(getk GADGET_SINK)) [p_chmask=$pm c_chmask=$cm]" ;; esac
        else say "ACTIVE DIRECTION: none"; fi
        local g gl=""; for g in "$CFG"/*; do [ -d "$g" ] && gl="$gl $(basename "$g")=[$(tr -d '\n' < "$g/UDC" 2>/dev/null)]"; done
        say "gadgets:${gl:- none}"
        say "default source: '$(default_source)'  default sink: '$(default_sink)'"
        [ -r "$STATE" ] && [ "$dd" = in ] && say "IN state: in_target used '$(getk IN_TARGET_USED)' suspended=$(getk IN_SUSPENDED) card-profile-off=$(getk IN_CARD_PROFILE_OFF) loopback=$(getk LOOPBACK_ID)"
        settings_report
        if [ "$dd" = in ] && [ "$(getk IN_TARGET_USED)" = m8 ]; then m8_feed_check "Status"; else m8_feed_check "Status" info; fi
        evcmd "pactl list short source-outputs (who has opened a capture stream)" 4000 pactl -s "$PULSE" list short source-outputs
        [ -r "$STATE" ] && say "ON state file present (ON was run and not turned off)" || say "no ON state file"
        evidence
        evcmd "pactl list short sinks" 4000 pactl -s "$PULSE" list short sinks
        ev "/proc/asound/cards" "$R/proc/asound/cards" 2000
        audio_diag
        status_verdict "$dd"
        say "=== STATUS done ==="
    }
    confirm() { # debug=0: wait up to 5 s for the UDC to reach "configured", log the final state either way
        local i=0 st=""
        while :; do
            st=$(cat "$UDCDIR"/*/state 2>/dev/null | head -n 3 | tr '\n' ' ')
            case "$st" in *configured*) break ;; esac
            [ $i -ge 5 ] && break
            sleep 1; i=$((i + 1))
        done
        case "$st" in *configured*) say "UDC state after ${i}s: $st(host enumerated the gadget)" ;; *) say "UDC state after ${i}s: $st(NOT configured: host not connected or not enumerating yet)" ;; esac
    }
    diag() { # bounded sampling after bind: does forcing device role make the phone appear (VBUS / UDC state)?
        local n=0 total=${BRICK_DIAG_SECS:-40} stp=${BRICK_DIAG_STEP:-2} ps="$R/sys/class/power_supply/axp2202-usb" cur prev="$TOOLS/.diag-dmesg-prev"
        say "--- diagnostics: every ${stp}s for ${total}s (is the phone plugged in now?) ---"
        $TO dmesg </dev/null 2>/dev/null | tail -n 15 > "$prev"
        while [ $((n * stp)) -lt "$total" ] && [ $((SECONDS - START)) -lt $((WD - 20)) ]; do
            say "[t+$((n * stp))s] $(udc_line) otg_role=$(otg_role) usb_ps: online=$(cat "$ps/online" 2>/dev/null) present=$(cat "$ps/present" 2>/dev/null) voltage_now=$(cat "$ps/voltage_now" 2>/dev/null)"
            cur="$TOOLS/.diag-dmesg-cur"
            $TO dmesg </dev/null 2>/dev/null | tail -n 15 > "$cur"
            grep -v -x -F -f "$prev" "$cur" 2>/dev/null | head -n 10 | while IFS= read -r l; do say "  dmesg: $l"; done
            cat "$cur" > "$prev" 2>/dev/null
            n=$((n + 1)); sleep "$stp"
        done
        say "--- diagnostics done ---"
    }
    step() { # step NAME FUNC
        if ! timeleft; then say "!! time budget used before step $1"; return 1; fi
        say ">>> step $1"; "$2"; local r=$?
        if [ $r = 0 ]; then say "<<< step $1 OK"; else say "!!! step $1 FAILED"; fi
        return $r
    }

    if [ "$ACT" = off ]; then
        say "worker: mode OFF (script direction $DIRN; unloads whichever direction is active: '$(getk DIRECTION)')"; do_off; true
    elif [ "$ACT" = m8relink ]; then
        say "worker: mode M8 RELINK"; do_relink
    elif [ "$ACT" = status ]; then
        say "worker: mode STATUS"; do_status
    else
        say "worker: mode ON (direction $DIRN)"
        REFUSED=0; CARD=""; KO=""; SEENREG=""
        DMESG_N=$($TO dmesg </dev/null 2>/dev/null | wc -l)   # marker: evidence prints dmesg lines after this
        if step check s_check && step exclusive s_exclusive && step state s_state && step usbmode s_usbmode && step insmod s_insmod \
           && step role s_role && step gadget s_mkgadget && step bind s_bind && step card s_card && step route s_route; then
            say "RESULT: USB audio is ON (UNVERIFIED that the phone hears anything)"
            if [ "$DEBUG" = 1 ]; then diag; evidence; else confirm; fi
        else
          if [ "$REFUSED" = 1 ]; then
            say "RESULT: refused, the other direction is active; nothing was changed"
          else
            say "RESULT: failure, restoring"
            [ "$DEBUG" = 1 ] && [ -d "$G" ] && grep -q '^CARDS_BEFORE=' "$STATE" 2>/dev/null && { diag; evidence; }   # debug=1 only: failed after bind, still collect the evidence
            [ -r "$STATE" ] || : > "$STATE"
            do_off
          fi
        fi
    fi
    say "worker finished in $((SECONDS - START)) s"
    exit 0
fi

# ---------------- PARENT: evidence line first, then worker + watchdog ----------------
mkdir -p "$TOOLS" 2>/dev/null
printf '\n########## STARTED %s (pid %s) mode=%s ##########\n' "$(ts)" "$$" "$MODE" >> "$LOG" 2>/dev/null
timeout 5 sync 2>/dev/null </dev/null
if command -v setsid >/dev/null 2>&1; then
    MODE="$MODE" setsid bash "$SELF" --worker </dev/null >/dev/null 2>&1 &
    GROUPED=1
else
    MODE="$MODE" bash "$SELF" --worker </dev/null >/dev/null 2>&1 &
    GROUPED=0
fi
WPID=$!
i=0
while [ $i -lt "$WD" ]; do
    kill -0 "$WPID" 2>/dev/null || break
    sleep 1; i=$((i + 1))
done
if kill -0 "$WPID" 2>/dev/null; then
    printf '\n!!! WATCHDOG: worker still running after %s s, killing it (%s). State may be half-done: run USB Audio OUT OFF (or IN OFF).\n' "$WD" "$(ts)" >> "$LOG" 2>/dev/null
    if [ "$GROUPED" = 1 ]; then kill -KILL -- "-$WPID" 2>/dev/null; fi
    for c in $(pgrep -P "$WPID" 2>/dev/null); do kill -KILL "$c" 2>/dev/null; done
    kill -KILL "$WPID" 2>/dev/null
fi
printf '########## ENDED %s (mode %s) ##########\n' "$(ts)" "$MODE" >> "$LOG" 2>/dev/null
timeout 5 sync 2>/dev/null </dev/null
exit 0
