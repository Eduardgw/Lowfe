# shellcheck shell=sh
# Lowfe - shared definitions (paths, configuration, lock, mpd).
# shellcheck disable=SC2034
# This file is sourced by both the CLI (lowfe) and the daemon (lowfe-daemon.sh).
# It is the SINGLE source of truth for paths and default values.

LOWFE_VERSION="2.1.0"
LOWFE_UNIT="lowfe.service"
LOWFE_OLD_UNIT="lowfe-radio.service"   # pre-plasmoid service (migrated by "setup")

: "${XDG_RUNTIME_DIR:=/run/user/$(id -u)}"
: "${XDG_CONFIG_HOME:=$HOME/.config}"
: "${XDG_STATE_HOME:=$HOME/.local/state}"

RUNTIME_DIR="$XDG_RUNTIME_DIR/lowfe"
STATE_FILE="$RUNTIME_DIR/state"
PIDFILE="$RUNTIME_DIR/daemon.pid"
MPD_SOCKET="$RUNTIME_DIR/mpd.sock"
MPD_CONF="$RUNTIME_DIR/mpd.conf"

CONFIG_DIR="$XDG_CONFIG_HOME/lowfe"
CONFIG_FILE="$CONFIG_DIR/lowfe.conf"
STATE_DIR="$XDG_STATE_HOME/lowfe"
MANUAL_LOCK="$STATE_DIR/manual_pause"
FULLSCREEN_LOCK="$STATE_DIR/fullscreen.lock"
MPD_DB="$STATE_DIR/mpd.db"
MPD_LOG="$STATE_DIR/mpd.log"            # mpd stderr (previous log rotated to mpd.log.1)
BAD_OUTPUTS="$STATE_DIR/bad_outputs"   # audio outputs that crashed mpd (one per line)

UNIT_DIR="$XDG_CONFIG_HOME/systemd/user"
UNIT_FILE="$UNIT_DIR/$LOWFE_UNIT"
BIN_LINK="$HOME/.local/bin/lowfe"
OLD_LOCK="$XDG_CONFIG_HOME/mpd/manual_pause"

# Lowfe mpd is dedicated: mpc always talks to its socket.
MPD_HOST="$MPD_SOCKET"
export MPD_HOST
unset MPD_PORT

# Configuration environment > file ($CONFIG_FILE) > default.
# The file is NEVER executed, it is parsed line by line (KEY=VALUE), and only known keys and validated values are accepted.

CONFIG_KEYS="MUSIC_DIR VOLUME_MAX SILENCE_DELAY ACTIVITY_LIMIT HIDE_DELAY HIDE_DELAY_AUDIO DEBOUNCE PIPEWIRE_WAIT MPRIS_IGNORE AUDIO_IGNORE MPD_OUTPUT LOG_LEVEL"

default_value() {
    case $1 in
        MUSIC_DIR)
            _music_dir=$(xdg-user-dir MUSIC 2>/dev/null)
            [ -n "$_music_dir" ] || _music_dir="$HOME/Music"
            printf "%s/Low-FI" "$_music_dir" ;;
        VOLUME_MAX)       printf "60" ;;
        SILENCE_DELAY)    printf "5" ;;
        ACTIVITY_LIMIT)   printf "160" ;;
        HIDE_DELAY)       printf "0.5" ;;
        HIDE_DELAY_AUDIO) printf "14" ;;
        DEBOUNCE)         printf "0.4" ;;
        PIPEWIRE_WAIT)    printf "24" ;;
        MPRIS_IGNORE)     printf "mpd firefox* plasma-browser-integration mpd.* chromium.* playerctld Dolphin" ;;
        AUDIO_IGNORE)     printf "plasmashell kwin_wayland cava mpd Music KWin Konsole libcanberra ZapZap System Lowfe" ;;
        MPD_OUTPUT)       printf "auto" ;;
        LOG_LEVEL)        printf "info" ;;
    esac
}

is_valid_key() {
    for _key in $CONFIG_KEYS; do
        [ "$_key" = "$1" ] && return 0
    done
    return 1
}

is_valid_value() {
    case $2 in *[[:cntrl:]]*) return 1 ;; esac
    case $1 in
        MUSIC_DIR)
            # double quotes and backslashes would break generated mpd.conf
            case $2 in *'"'*|*\*) return 1 ;; esac ;;
        VOLUME_MAX)
            case $2 in ""|*[!0-9]*) return 1 ;; esac
            [ "$2" -ge 1 ] && [ "$2" -le 100 ] || return 1 ;;
        SILENCE_DELAY|ACTIVITY_LIMIT|PIPEWIRE_WAIT)
            case $2 in ""|*[!0-9]*) return 1 ;; esac ;;
        HIDE_DELAY|HIDE_DELAY_AUDIO|DEBOUNCE)
            case $2 in ""|*[!0-9.]*|.*|*.|*.*.*) return 1 ;; esac ;;
        MPD_OUTPUT)
            case $2 in auto|pipewire|pulse|alsa|null) ;; *) return 1 ;; esac ;;
        LOG_LEVEL)
            case $2 in info|debug) ;; *) return 1 ;; esac ;;
    esac
    return 0
}

# Reads config file into CF_<KEY> variables, last occurrence wins.
load_config() {
    [ -f "$CONFIG_FILE" ] || return 0
    while IFS= read -r _line || [ -n "$_line" ]; do
        case $_line in ""|"#"*) continue ;; esac
        _key=${_line%%=*}
        [ "$_key" != "$_line" ] || continue
        _val=${_line#*=}
        is_valid_key "$_key" || continue
        is_valid_value "$_key" "$_val" || continue
        eval "CF_$_key=\$_val"
    done < "$CONFIG_FILE"
}

apply_config() {
    load_config
    for _key in $CONFIG_KEYS; do
        eval "_val=\${$_key:-}"
        if [ -n "$_val" ] && is_valid_value "$_key" "$_val"; then
            continue
        fi
        eval "_val=\${CF_$_key:-}"
        [ -n "$_val" ] || _val=$(default_value "$_key")
        eval "$_key=\$_val"
    done
}

save_config() {
    mkdir -p "$CONFIG_DIR" || return 1
    _tmp="$CONFIG_FILE.tmp.$$"
    _found=0
    {
        if [ -f "$CONFIG_FILE" ]; then
            while IFS= read -r _line || [ -n "$_line" ]; do
                case $_line in
                    "$1="*)
                        if [ "$_found" -eq 0 ]; then
                            printf "%s=%s\n" "$1" "$2"
                            _found=1
                        fi ;;
                    *) printf "%s\n" "$_line" ;;
                esac
            done < "$CONFIG_FILE"
        fi
        [ "$_found" -eq 1 ] || printf "%s=%s\n" "$1" "$2"
    } > "$_tmp" && mv -f "$_tmp" "$CONFIG_FILE"
}

# Manual and lock
lock_exists() { [ -f "$MANUAL_LOCK" ]; }
create_lock() { mkdir -p "$STATE_DIR" && : > "$MANUAL_LOCK"; }
remove_lock() { rm -f "$MANUAL_LOCK"; }

# Dedicated mpd
is_bad_output()   { [ -f "$BAD_OUTPUTS" ] && grep -qx "$1" "$BAD_OUTPUTS"; }
mark_bad_output() { mkdir -p "$STATE_DIR" && { is_bad_output "$1" || printf "%s\n" "$1" >> "$BAD_OUTPUTS"; }; }

mpd_output() {
    if [ "$MPD_OUTPUT" != auto ]; then
        printf "%s" "$MPD_OUTPUT"
        return
    fi
    _plugins=$(mpd --version 2>/dev/null | awk '/^Output plugins:/ { getline; print; exit }')
    _has_pulse=0
    if command -v pactl >/dev/null 2>&1 && pactl info >/dev/null 2>&1; then _has_pulse=1; fi
    for _pass in 1 2; do
        for _out in pulse pipewire alsa; do
            case " $_plugins " in *" $_out "*) ;; *) continue ;; esac
            [ "$_out" = pulse ] && [ "$_has_pulse" -eq 0 ] && continue
            [ "$_pass" -eq 1 ] && is_bad_output "$_out" && continue
            printf "%s" "$_out"
            return
        done
    done
    printf "alsa"
}

# Generates mpd.conf from the current configuration.
mpd_generate_conf() {
    mkdir -p "$RUNTIME_DIR" "$STATE_DIR" || return 1
    _out=$(mpd_output)
    USED_OUTPUT=$_out
    {
        printf "music_directory \"%s\"\n" "$MUSIC_DIR"
        printf "db_file \"%s\"\n" "$MPD_DB"
        printf "bind_to_address \"%s\"\n" "$MPD_SOCKET"
        printf "auto_update \"yes\"\n"
        printf "restore_paused \"no\"\n"
        printf "audio_output {\n    type \"%s\"\n    name \"Lowfe\"\n    mixer_type \"software\"\n}\n" "$_out"
    } > "$MPD_CONF"
}

# Relevant mpd log lines
mpd_relevant_log() {
    _log_file=${1:-$MPD_LOG}
    [ -f "$_log_file" ] || return 0
    grep -viE "alsa lib|jack|fluidsynth|avahi|zeroconf|timidity|wildmidi|cannot connect to server|decoder plugin .* is unavailable|failed to open .*mpd\.db|^([0-9T:+-]+ )?(player|update|database|config|decoder):" "$_log_file" | tail -n "${2:-10}"
}