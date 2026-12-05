#!/bin/sh
# Lowfe - event-driven lofi radio daemon with dedicated MPD.
# Widget state $XDG_RUNTIME_DIR/lowfe/state (empty = hidden).
# Normally started by systemd via lowfe daemon

LOWFE_DIR=$(cd "$(dirname "$0")" && pwd -P) || exit 1
# shellcheck source=lowfe-common.sh
. "$LOWFE_DIR/lowfe-common.sh"
apply_config

FAST_STEP=5
FAST_SPEED=0.10
SLOW_STEP=2
SLOW_SPEED=0.20

# Log levels (journald <N> prefix): 3 err, 4 warning, 5 notice, 6 info (default), 7 debug (LOG_LEVEL=debug)
LOG_NUM=6
[ "$LOG_LEVEL" = debug ] && LOG_NUM=7
log() { [ "$1" -le "$LOG_NUM" ] || return 0; LOG_N=$1; LOG_C=$2; shift 2; printf "<%s>[%s] %s\n" "$LOG_N" "$LOG_C" "$*"; }

umask 077
RUN_DIR="$RUNTIME_DIR"
EVENTS_FIFO="$RUN_DIR/events"
MPRIS_PREFIX="org.mpris.MediaPlayer2."
NL="
"

LOFI_PLAYING=0
LOFI_WAS_RESET=0
EXTERNAL_ACTIVE=0
SCREEN_LOCKED=0
LOCK_ACTIVE=0
LOCK_HIDDEN=0
AUDIO_HIDDEN=0
ACTIVE_AUDIO=""
AUDIO_SOURCE=""
ACTIVE_APP=""
MPRIS_LIST=""
PW_FAILED=0
MPD_MISMATCH=0
SILENCE_ARMED=0
GEN_SILENCE=0
GEN_LONG=0
GEN_HIDE=0
GEN_HIDE_AUDIO=0
EVAL_PENDING=0
PW_PENDING=0
LAST_PUBLISHED=""
LAST_TRACK=""
CURRENT_COVER=""
OLD_COVER=""
COVER_N=0
POLL_AUDIO=0
POLL_LOCK=0
MPD_SUP=""
EXIT_CODE=0
USED_OUTPUT=""
PLAY_T=0
PLAYLIST_READY=0
REASON=""

# Records WHYYYYYYYYY lofi is (or is not) playing: the "why" file is read by "lowfe status/doctor" and the widget
set_reason() {
    printf "%s\n" "$1" > "$RUN_DIR/why.tmp" && mv -f "$RUN_DIR/why.tmp" "$RUN_DIR/why"
    [ "$REASON" = "${1%%:*}" ] && return
    REASON=${1%%:*}
    log 7 reason "$2"
}

extract_cover() {
    LAST_TRACK=$1
    COVER_N=$((COVER_N + 1))
    NEW_COVER="$RUN_DIR/cover_$COVER_N"
    # Incremental filename avoids QML texture caching
    mpc readpicture "$1" > "$NEW_COVER" 2>/dev/null
    [ -s "$NEW_COVER" ] || mpc albumart "$1" > "$NEW_COVER" 2>/dev/null
    OLD_COVER=$CURRENT_COVER
    if [ -s "$NEW_COVER" ]; then
        CURRENT_COVER=$NEW_COVER
    else
        rm -f "$NEW_COVER"
        CURRENT_COVER=""
    fi
}

publish_state() {
    OUT=$(mpc -f "%artist%@@%title%@@%album%@@%file%" status 2>/dev/null)
    L1=${OUT%%"$NL"*}
    REST=${OUT#*"$NL"}
    [ "$REST" = "$OUT" ] && REST=""
    L2=${REST%%"$NL"*}

    case $L2 in
        "[playing]"*) STATUS=playing ;;
        "[paused]"*)  STATUS=paused ;;
        *)            STATUS=stopped ;;
    esac

    if [ "$LOFI_PLAYING" -eq 1 ] && [ "$STATUS" != "playing" ]; then
        if [ "$MPD_MISMATCH" -eq 0 ]; then
            MPD_MISMATCH=1
            ERROR=${OUT#*ERROR:}
            [ "$ERROR" = "$OUT" ] && ERROR=""
            ERROR=${ERROR%%"$NL"*}
            log 4 mpd "unexpected state status=$STATUS${ERROR:+ error=$ERROR}"
        fi
    else
        MPD_MISMATCH=0
    fi

    ARTIST=""
    TITLE=""
    ALBUM=""
    if [ "$STATUS" != "stopped" ]; then
        R=$L1
        ARTIST=${R%%@@*}; R=${R#*@@}
        TITLE=${R%%@@*};  R=${R#*@@}
        ALBUM=${R%%@@*};   TRACK_FILE=${R#*@@}
        [ -n "$TRACK_FILE" ] && [ "$TRACK_FILE" != "$LAST_TRACK" ] && extract_cover "$TRACK_FILE"
    fi

    LINE="$STATUS@@$ARTIST@@$TITLE@@$ALBUM@@$CURRENT_COVER"
    [ "$LINE" = "$LAST_PUBLISHED" ] && return

    printf "%s\n" "$LINE" > "$STATE_FILE.tmp" && mv -f "$STATE_FILE.tmp" "$STATE_FILE" || return
    LAST_PUBLISHED=$LINE
    log 7 widget "$STATUS | ${ARTIST:--} - ${TITLE:--}"

    [ -n "$OLD_COVER" ] && { rm -f "$OLD_COVER"; OLD_COVER=""; }
}

hide_widget() {
    [ -n "$LAST_PUBLISHED" ] || return
    : > "$STATE_FILE"
    rm -f "$CURRENT_COVER" "$OLD_COVER"
    CURRENT_COVER=""
    OLD_COVER=""
    LAST_TRACK=""
    LAST_PUBLISHED=""
    log 7 widget "hidden reason=$1"
}

publish_if_visible() {
    [ "$LOCK_HIDDEN" -eq 0 ] && [ "$AUDIO_HIDDEN" -eq 0 ] && [ -z "$MPRIS_LIST" ] && publish_state
}

# Generational timer: increments GEN_* to invalidate pending timers without kill
timer() { ( sleep "$2"; echo "T $1 $3" >&3 ) & }

arm_silence() {
    [ "$SILENCE_ARMED" -eq 0 ] || return
    SILENCE_ARMED=1
    GEN_SILENCE=$((GEN_SILENCE + 1))
    timer silence "$SILENCE_DELAY" "$GEN_SILENCE"
}

cancel_silence() {
    SILENCE_ARMED=0
    GEN_SILENCE=$((GEN_SILENCE + 1))
}

evaluate_audio() {
    if command -v pactl >/dev/null 2>&1; then
        ACTIVE_AUDIO=$(
            pactl list sink-inputs 2>/dev/null | awk -v ignore_list="$AUDIO_IGNORE" '
                BEGIN {
                    n = split(ignore_list, list, " ")
                    for (i = 1; i <= n; i++) ignore[list[i]] = 1
                }
                function check_stream() {
                    if (in_block && corked != "yes" && mute != "yes" && vol > 0 \
                        && media != "AudioCallbackDriver" && app != "" && !(app in ignore)) {
                        print app
                        found = 1
                        exit
                    }
                }
                /^Sink Input #[0-9]+/ {
                    check_stream()
                    in_block = 1; corked = "no"; mute = "no"; vol = 100; app = ""; media = ""
                    next
                }
                in_block && /^[[:space:]]*Corked:/ { corked = $2; next }
                in_block && /^[[:space:]]*Mute:/   { mute = $2; next }
                in_block && /^[[:space:]]*Volume:/ {
                    vol = 0
                    line = $0
                    while (match(line, /[0-9]+%/)) {
                        v = substr(line, RSTART, RLENGTH - 1) + 0
                        if (v > vol) vol = v
                        line = substr(line, RSTART + RLENGTH)
                    }
                    next
                }
                in_block && /^[[:space:]]*application\.name = / {
                    gsub(/^[[:space:]]*application\.name = "|"$/, "")
                    app = $0
                    next
                }
                in_block && app == "" && /^[[:space:]]*application\.process\.binary = / {
                    gsub(/^[[:space:]]*application\.process\.binary = "|"$/, "")
                    app = $0
                    next
                }
                in_block && /^[[:space:]]*media\.name = / {
                    gsub(/^[[:space:]]*media\.name = "|"$/, "")
                    media = $0
                    next
                }
                END {
                    if (!found) check_stream()
                    if (NR == 0) print "@@NO_PIPEWIRE@@"
                }
            '
        )
    else
        ACTIVE_AUDIO=$(
            wpctl status 2>/dev/null | awk -v ignore_list="$AUDIO_IGNORE" '
                BEGIN {
                    n = split(ignore_list, list, " ")
                    for (i = 1; i <= n; i++) ignore[list[i]] = 1
                }
                /Streams:/ { in_streams = 1; current_app = ""; next }
                in_streams && /^[^[:alnum:]]*(Clients|Devices|Sinks|Sources|Filters|Video|Settings):/ {
                    in_streams = 0; current_app = ""; next
                }
                in_streams && /[0-9]+\./ && !/output_|input_|monitor_/ {
                    sub(/^[^0-9]*[0-9]+\.[[:space:]]*/, "")
                    current_app = $0
                    next
                }
                in_streams && />/ && /\[active\]/ {
                    if (current_app != "" && !(current_app in ignore)) {
                        print current_app
                        exit
                    }
                }
                END { if (NR == 0) print "@@NO_PIPEWIRE@@" }
            '
        )
    fi

    if [ "$ACTIVE_AUDIO" = "@@NO_PIPEWIRE@@" ]; then
        ACTIVE_AUDIO=""
        AUDIO_SOURCE=unavailable
        if [ "$PW_FAILED" -eq 0 ]; then
            PW_FAILED=1
            log 4 audio "pipewire not responding; retrying every 5s"
        fi
        return
    fi
    [ "$PW_FAILED" -eq 1 ] && { PW_FAILED=0; log 6 audio "pipewire responded again"; }
    AUDIO_SOURCE=audio
}

fade_out_and_pause() {
    STEP=$1
    SPEED=$2
    # mpc pads the number with spaces (" 60%"): without stripping them, fade would always start from VOLUME_MAX
    CURRENT_VOL=$(mpc status "%volume%" 2>/dev/null | tr -d " %")
    case $CURRENT_VOL in ""|*[!0-9]*) CURRENT_VOL=$VOLUME_MAX ;; esac

    while [ "$CURRENT_VOL" -gt 0 ]; do
        CURRENT_VOL=$((CURRENT_VOL - STEP))
        [ "$CURRENT_VOL" -lt 0 ] && CURRENT_VOL=0
        mpc -q volume "$CURRENT_VOL"
        sleep "$SPEED"
    done
    mpc -q pause || log 3 mpd "mpc pause failed"
}

play_and_fade_in() {
    STEP=$1
    SPEED=$2
    mpc -q volume 0
    sleep 0.05
    mpc -q play || log 3 mpd "mpc play failed"

    CURRENT_VOL=0
    while [ "$CURRENT_VOL" -lt "$VOLUME_MAX" ]; do
        CURRENT_VOL=$((CURRENT_VOL + STEP))
        [ "$CURRENT_VOL" -gt "$VOLUME_MAX" ] && CURRENT_VOL=$VOLUME_MAX
        mpc -q volume "$CURRENT_VOL"
        sleep "$SPEED"
    done
}

is_blocked() { [ "$SCREEN_LOCKED" -eq 1 ] || [ "$LOCK_ACTIVE" -eq 1 ]; }

block_playback() {
    cancel_silence
    GEN_LONG=$((GEN_LONG + 1))
    EXTERNAL_ACTIVE=0
}

stop_lofi_slow() {
    [ "$LOFI_PLAYING" -eq 1 ] || return
    log 6 pause "reason=$1"
    fade_out_and_pause "$SLOW_STEP" "$SLOW_SPEED"
    LOFI_PLAYING=0
}

reevaluate() {
    if is_blocked; then
        if [ "$LOCK_ACTIVE" -eq 1 ]; then
            set_reason locked:manual "manual pause active (run 'lowfe on' to resume)"
        else
            set_reason locked:screen "screen locked"
        fi
        return
    fi

    if [ -n "$MPRIS_LIST" ]; then
        P=${MPRIS_LIST# }
        P=${P%% *}
        ACTIVE_AUDIO="mpris:${P#"$MPRIS_PREFIX"}"
    else
        evaluate_audio
        if [ "$AUDIO_SOURCE" = "unavailable" ]; then
            set_reason pipewire_unavailable "PipeWire unavailable (wpctl not responding)"
            [ "$PW_PENDING" -eq 0 ] && { PW_PENDING=1; timer pw 5 0; }
            return
        fi
    fi

    if [ -n "$ACTIVE_AUDIO" ]; then
        ACTIVE_APP=$ACTIVE_AUDIO
        set_reason "external:$ACTIVE_AUDIO" "other audio active: $ACTIVE_AUDIO"
        cancel_silence
        [ "$EXTERNAL_ACTIVE" -eq 0 ] || return
        EXTERNAL_ACTIVE=1
        log 7 audio "external started app=$ACTIVE_APP"

        if [ "$LOFI_PLAYING" -eq 1 ]; then
            log 6 pause "reason=external app=$ACTIVE_APP"
            fade_out_and_pause "$FAST_STEP" "$FAST_SPEED"
            LOFI_PLAYING=0
            LOFI_WAS_RESET=0
        fi
        if [ "$AUDIO_HIDDEN" -eq 0 ]; then
            GEN_HIDE_AUDIO=$((GEN_HIDE_AUDIO + 1))
            timer hide_audio "$HIDE_DELAY_AUDIO" "$GEN_HIDE_AUDIO"
        fi
        if [ "$LOFI_WAS_RESET" -eq 0 ]; then
            GEN_LONG=$((GEN_LONG + 1))
            timer long "$ACTIVITY_LIMIT" "$GEN_LONG"
        fi
    else
        if [ "$EXTERNAL_ACTIVE" -eq 1 ]; then
            EXTERNAL_ACTIVE=0
            GEN_LONG=$((GEN_LONG + 1))
            log 7 audio "external stopped app=$ACTIVE_APP"
        fi
        if [ "$LOFI_PLAYING" -eq 0 ]; then
            arm_silence
            [ "$PLAYLIST_READY" -eq 1 ] && set_reason waiting_silence "waiting ${SILENCE_DELAY}s of silence to start"
        fi
    fi
}

handle_silence() {
    SILENCE_ARMED=0
    is_blocked && return
    [ "$LOFI_PLAYING" -eq 0 ] || return
    [ "$PLAYLIST_READY" -eq 1 ] || return

    AUDIO_HIDDEN=0
    GEN_HIDE_AUDIO=$((GEN_HIDE_AUDIO + 1))
    LOFI_PLAYING=1
    LOFI_WAS_RESET=0
    EXTERNAL_ACTIVE=0
    MPD_MISMATCH=0
    log 6 play "reason=silence delay=${SILENCE_DELAY}s"
    set_reason playing "playing"
    PLAY_T=$(date +%s)
    play_and_fade_in "$FAST_STEP" "$FAST_SPEED"
    publish_if_visible
}

handle_long_usage() {
    [ "$EXTERNAL_ACTIVE" -eq 1 ] && [ "$LOFI_WAS_RESET" -eq 0 ] || return
    is_blocked && return
    log 5 reset "reason=long_usage after=${ACTIVITY_LIMIT}s app=$ACTIVE_APP"
    mpc -q next
    mpc -q stop
    LOFI_WAS_RESET=1
}

handle_hide_audio() {
    [ "$EXTERNAL_ACTIVE" -eq 1 ] || return
    AUDIO_HIDDEN=1
    hide_widget "external activity for ${HIDE_DELAY_AUDIO}s ($ACTIVE_APP)"
}

handle_lock() {
    if [ -f "$MANUAL_LOCK" ]; then
        [ "$LOCK_ACTIVE" -eq 0 ] || return
        LOCK_ACTIVE=1
        log 6 lock "enabled"
        set_reason locked:manual "manual pause active (run 'lowfe on' to resume)"
        GEN_HIDE=$((GEN_HIDE + 1))
        timer hide "$HIDE_DELAY" "$GEN_HIDE"
        block_playback
        stop_lofi_slow "manual"
        publish_if_visible
    else
        [ "$LOCK_ACTIVE" -eq 1 ] || return
        LOCK_ACTIVE=0
        LOCK_HIDDEN=0
        GEN_HIDE=$((GEN_HIDE + 1))
        log 6 lock "removed"
        publish_if_visible
        reevaluate
    fi
}

handle_hide_lock() {
    [ -f "$MANUAL_LOCK" ] || return
    LOCK_HIDDEN=1
    hide_widget "manual pause for more than ${HIDE_DELAY}s"
}

on_screen_changed() {
    if [ "$1" -eq 1 ]; then
        [ "$SCREEN_LOCKED" -eq 0 ] || return
        SCREEN_LOCKED=1
        log 7 screen "locked"
        set_reason locked:screen "screen locked"
        block_playback
        stop_lofi_slow "screen"
    else
        [ "$SCREEN_LOCKED" -eq 1 ] || return
        SCREEN_LOCKED=0
        log 7 screen "unlocked"
        publish_if_visible
        reevaluate
    fi
}

is_mpris_ignored() {
    set -f
    for PATTERN in $MPRIS_IGNORE; do
        # shellcheck disable=SC2254
        case $1 in
            $PATTERN) set +f; return 0 ;;
        esac
    done
    set +f
    return 1
}

mpris_add() {
    is_mpris_ignored "${1#"$MPRIS_PREFIX"}" && return
    case " $MPRIS_LIST " in *" $1 "*) return ;; esac
    MPRIS_LIST="$MPRIS_LIST $1"
    AUDIO_HIDDEN=1
    GEN_HIDE_AUDIO=$((GEN_HIDE_AUDIO + 1))
    log 7 mpris "added ${1#"$MPRIS_PREFIX"}"
    hide_widget "MPRIS registered"
    reevaluate
}

mpris_del() {
    case " $MPRIS_LIST " in *" $1 "*) ;; *) return ;; esac
    NEW_LIST=""
    for PATTERN in $MPRIS_LIST; do
        [ "$PATTERN" = "$1" ] || NEW_LIST="$NEW_LIST $PATTERN"
    done
    MPRIS_LIST=$NEW_LIST
    log 7 mpris "removed ${1#"$MPRIS_PREFIX"}"
    [ -n "$MPRIS_LIST" ] || reevaluate
}

poll_audio() {
    [ "$POLL_AUDIO" -eq 0 ] || return
    POLL_AUDIO=1
    log 4 monitor "no pactl: polling every 2s"
    ( while sleep 2; do echo A >&3; done ) &
}

poll_lock() {
    [ "$POLL_LOCK" -eq 0 ] || return
    POLL_LOCK=1
    log 4 monitor "no inotifywait: polling every 2s"
    (
        PREV=0; [ -f "$MANUAL_LOCK" ] && PREV=1
        while sleep 2; do
            CURR=0; [ -f "$MANUAL_LOCK" ] && CURR=1
            [ "$CURR" -ne "$PREV" ] && { PREV=$CURR; echo F >&3; }
        done
    ) &
}

start_audio_monitor() {
    if command -v pactl >/dev/null 2>&1; then
        (
            pactl subscribe 2>/dev/null |
                while IFS= read -r LINE; do
                    case $LINE in *sink-input*) echo A >&3 ;; esac
                done
            echo A_DEAD >&3
        ) &
    else
        poll_audio
    fi
}

start_dbus_monitor() {
    if ! command -v dbus-monitor >/dev/null 2>&1; then
        log 4 monitor "no dbus-monitor: MPRIS and screen lock not tracked"
        return
    fi
    (
        K=0
        dbus-monitor --session \
            "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0namespace='org.mpris.MediaPlayer2'" \
            "type='signal',interface='org.freedesktop.ScreenSaver',member='ActiveChanged'" \
            2>/dev/null |
            while IFS= read -r LINE; do
                case $LINE in
                    *member=NameOwnerChanged*) K=1 ;;
                    *"boolean true"*)  echo L1 >&3 ;;
                    *"boolean false"*) echo L0 >&3 ;;
                    *"string \""*)
                        V=${LINE#*\"}
                        V=${V%\"*}
                        if [ "$K" -eq 1 ]; then
                            NM=$V; K=2
                        elif [ "$K" -eq 2 ]; then
                            PREV_OWNER=$V; K=3
                        elif [ "$K" -eq 3 ]; then
                            K=0
                            case $NM in
                                "$MPRIS_PREFIX"*)
                                    if [ -z "$V" ]; then
                                        echo "P- $NM" >&3
                                    elif [ -z "$PREV_OWNER" ]; then
                                        echo "P+ $NM" >&3
                                    fi
                                    ;;
                            esac
                        fi
                        ;;
                esac
            done
        echo DB_DEAD >&3
    ) &
}

start_lock_monitor() {
    LOCK_DIR=${MANUAL_LOCK%/*}
    LOCK_NAME=${MANUAL_LOCK##*/}
    if command -v inotifywait >/dev/null 2>&1 && [ -d "$LOCK_DIR" ]; then
        (
            inotifywait -m -q -e create -e delete -e moved_to -e moved_from \
                --format "%f" "$LOCK_DIR" 2>/dev/null |
                while IFS= read -r LINE; do
                    [ "$LINE" = "$LOCK_NAME" ] && echo F >&3
                done
            echo F_DEAD >&3
        ) &
    else
        poll_lock
    fi
}

start_mpd_monitor() {
    (
        while :; do
            if mpc -q idle player >/dev/null 2>&1; then
                echo M >&3
            else
                sleep 5
            fi
        done
    ) &
}

collect_children() {
    set -- $(pgrep -P "$1" 2>/dev/null)
    while [ $# -gt 0 ]; do
        if [ "$1" != "$MPD_SUP" ]; then
            PID_LIST="$PID_LIST $1"
            collect_children "$1"
        fi
        shift
    done
}

stop_mpd() {
    [ -n "$MPD_SUP" ] || return 0
    kill "$MPD_SUP" 2>/dev/null
    wait "$MPD_SUP" 2>/dev/null   # supervisor exits only after mpd terminates
    MPD_SUP=""
}

shutdown_service() {
    trap "" INT TERM
    IFS=" $NL" # restore IFS in case a signal interrupted read with a custom IFS
    log 5 service "shutting down"

    if command -v pgrep >/dev/null 2>&1; then
        PID_LIST=""
        collect_children $$
        # shellcheck disable=SC2086
        [ -n "$PID_LIST" ] && kill $PID_LIST 2>/dev/null
    fi

    : > "$STATE_FILE"
    [ "$LOFI_PLAYING" -eq 1 ] && fade_out_and_pause "$FAST_STEP" "$FAST_SPEED"
    stop_mpd
    rm -rf "$RUN_DIR"
    exit "$EXIT_CODE"
}

# Starts dedicated mpd as a child of the daemon. The supervisor subshell forwards
# TERM to mpd and notifies the main loop (MPD_DEAD) if it crashes.
start_mpd() {
    command -v mpd >/dev/null 2>&1 || { log 3 mpd "mpd not found"; exit 78; }
    command -v mpc >/dev/null 2>&1 || { log 3 mpd "mpc not found"; exit 78; }
    [ -d "$MUSIC_DIR" ] || { log 3 mpd "music directory does not exist: $MUSIC_DIR"; exit 78; }
    mpd_generate_conf || { log 3 mpd "failed to generate $MPD_CONF"; exit 1; }
    rm -f "$MPD_SOCKET"
    [ -f "$MPD_LOG" ] && mv -f "$MPD_LOG" "$MPD_LOG.1"

    (
        mpd --no-daemon --stderr "$MPD_CONF" 3>&- 2>>"$MPD_LOG" &
        P=$!
        trap 'kill "$P" 2>/dev/null' TERM INT
        wait "$P"
        echo "MPD_DEAD $?" >&3
    ) &
    MPD_SUP=$!

    WAIT_COUNT=0
    until [ -S "$MPD_SOCKET" ] && mpc -q status >/dev/null 2>&1; do
        if ! kill -0 "$MPD_SUP" 2>/dev/null || [ "$WAIT_COUNT" -ge 100 ]; then
            MPD_ERROR=$(mpd_relevant_log "$MPD_LOG" 2 | tr "\n" " ")
            log 3 mpd "mpd failed to start${MPD_ERROR:+: $MPD_ERROR}"
            stop_mpd
            exit 1
        fi
        sleep 0.1
        WAIT_COUNT=$((WAIT_COUNT + 1))
    done
    log 6 mpd "ready output=$USED_OUTPUT"
}

# Initial player state. Fast: library is indexed in the background (load_library).
prepare_mpd() {
    # One command per call: not every mpc version supports chaining.
    mpc -q stop
    mpc -q volume 0
    mpc -q clear
    mpc -q repeat on
    mpc -q random on
}

# Dedicated mpd database starts empty: initial indexing of a large library can take minutes.
# It runs in the background so the daemon stays responsive.
load_library() {
    (
        (
            while kill -0 "$$" 2>/dev/null; do
                sleep 2
                echo "BI $(mpc stats 2>/dev/null | awk '/^Songs:/ { print $2 }')" >&3
            done
        ) &
        PROGRESS_PID=$!
        mpc -q update --wait >/dev/null 2>&1
        kill "$PROGRESS_PID" 2>/dev/null
        mpc -q add / 2>/dev/null
        echo "BP $(mpc -f "" playlist 2>/dev/null | wc -l)" >&3
    ) &
}

# Ensures a single daemon instance.
lock_instance() {
    if [ -f "$PIDFILE" ]; then
        OTHER_PID=$(cat "$PIDFILE" 2>/dev/null)
        if [ -n "$OTHER_PID" ] && kill -0 "$OTHER_PID" 2>/dev/null \
            && tr "\0" " " < "/proc/$OTHER_PID/cmdline" 2>/dev/null | grep -q "lowfe"; then
            log 3 service "already running pid=$OTHER_PID"
            exit 75
        fi
    fi
    mkdir -p "$RUN_DIR" "$STATE_DIR"
    printf "%s\n" "$$" > "$PIDFILE"
}

wait_for_pipewire() {
    command -v wpctl >/dev/null 2>&1 || return
    WAIT_SEC=0
    while [ -z "$(wpctl status 2>/dev/null)" ]; do
        if [ "$WAIT_SEC" -ge "$PIPEWIRE_WAIT" ]; then
            log 4 audio "pipewire did not respond within ${PIPEWIRE_WAIT}s; continuing"
            return
        fi
        sleep 1
        WAIT_SEC=$((WAIT_SEC + 1))
    done
    [ "$WAIT_SEC" -eq 0 ] || log 7 audio "pipewire ready after ${WAIT_SEC}s"
}

# Initialization
lock_instance
rm -f "$STATE_FILE" "$STATE_FILE.tmp" "$EVENTS_FIFO" "$RUN_DIR"/cover_*

# FIFO kept open on fd 3 and unlinked from disk; inherited by event producers
mkfifo "$EVENTS_FIFO" || { log 3 service "failed to create event channel"; exit 1; }
exec 3<>"$EVENTS_FIFO"
rm -f "$EVENTS_FIFO"

trap "shutdown_service" INT TERM

log 6 service "started v$LOWFE_VERSION"
log 7 service "pid=$$ silence=${SILENCE_DELAY}s long_usage=${ACTIVITY_LIMIT}s mpris_ignore=[$MPRIS_IGNORE]"

# PipeWire first, outputs like "pulse" fail if the audio server is not up yet.
wait_for_pipewire
start_mpd
prepare_mpd
set_reason indexing:0 "indexing music library (first run may take a while)"
load_library

start_audio_monitor
start_dbus_monitor
start_lock_monitor
start_mpd_monitor

log 7 service "ready"

case $(busctl --user call org.freedesktop.ScreenSaver /org/freedesktop/ScreenSaver \
    org.freedesktop.ScreenSaver GetActive 2>/dev/null) in
    "b true"*) on_screen_changed 1 ;;
esac

for NAME in $(busctl --user --no-legend --no-pager list 2>/dev/null |
    awk '$1 ~ /^org\.mpris\.MediaPlayer2\./ { print $1 }'); do
    mpris_add "$NAME"
done

if [ -f "$MANUAL_LOCK" ]; then
    handle_lock
else
    publish_if_visible
    reevaluate
fi

READ_FAILURES=0
while :; do
    if ! IFS=" " read -r EV ARG1 ARG2 <&3; then
        READ_FAILURES=$((READ_FAILURES + 1))
        [ "$READ_FAILURES" -gt 5 ] && { log 3 service "repeated failure reading events"; shutdown_service; }
        continue
    fi
    READ_FAILURES=0

    case $EV in
        A)
            if [ -z "$MPRIS_LIST" ] && [ "$EVAL_PENDING" -eq 0 ]; then
                EVAL_PENDING=1
                timer eval "$DEBOUNCE" 0
            fi
            ;;
        M)       publish_if_visible ;;
        F)       handle_lock ;;
        L1)      on_screen_changed 1 ;;
        L0)      on_screen_changed 0 ;;
        P+)      mpris_add "$ARG1" ;;
        P-)      mpris_del "$ARG1" ;;
        A_DEAD)  log 4 monitor "pactl exited"; poll_audio ;;
        F_DEAD)  log 4 monitor "inotifywait exited"; poll_lock ;;
        DB_DEAD) log 4 monitor "dbus-monitor exited: MPRIS and screen lock not tracked" ;;
        BI)
            case $ARG1 in ""|*[!0-9]*) ARG1=0 ;; esac
            [ "$PLAYLIST_READY" -eq 1 ] || set_reason "indexing:$ARG1" "indexing music library"
            ;;
        BP)
            case $ARG1 in ""|*[!0-9]*) ARG1=0 ;; esac
            if [ "$ARG1" -gt 0 ]; then
                PLAYLIST_READY=1
                log 6 library "ready tracks=$ARG1"
                reevaluate
            else
                set_reason empty_library "no tracks found in $MUSIC_DIR (formats supported by mpd? after adding music: lowfe restart)"
            fi
            ;;
        MPD_DEAD)
            case $ARG1 in
                137) CAUSE="SIGKILL" ;;
                139) CAUSE="SIGSEGV (segmentation fault)" ;;
                134) CAUSE="SIGABRT" ;;
                *)   CAUSE="status ${ARG1:-?}" ;;
            esac
            log 3 mpd "exited unexpectedly cause=$CAUSE output=$USED_OUTPUT"
            # died shortly after starting playback: audio output is suspect; next attempt tries another
            if [ "$MPD_OUTPUT" = auto ] && [ "$LOFI_PLAYING" -eq 1 ] && [ $(( $(date +%s) - PLAY_T )) -le 30 ]; then
                mark_bad_output "$USED_OUTPUT"
                log 4 mpd "output=$USED_OUTPUT marked as problematic"
            fi
            EXIT_CODE=1
            shutdown_service
            ;;
        T)
            case $ARG1 in
                eval)       EVAL_PENDING=0; reevaluate ;;
                pw)         PW_PENDING=0; reevaluate ;;
                silence)    [ "$ARG2" = "$GEN_SILENCE" ] && handle_silence ;;
                long)       [ "$ARG2" = "$GEN_LONG" ] && handle_long_usage ;;
                hide)       [ "$ARG2" = "$GEN_HIDE" ] && handle_hide_lock ;;
                hide_audio) [ "$ARG2" = "$GEN_HIDE_AUDIO" ] && handle_hide_audio ;;
            esac
            ;;
    esac
done