#!/bin/sh

TRAVA="$HOME/.config/mpd/manual_pause"
APP_NAME="Rádio Low-Fi"
TEMPO_EXIBICAO="-t 1550"
SYNC_TAG="-h string:x-canonical-private-synchronous:lofi-toggle --hint=string:transient:true"


SOM_LIGAR="/usr/share/sounds/oxygen/stereo/audio-volume-change.ogg"
SOM_DESLIGAR="/usr/share/sounds/oxygen/stereo/dialog-information.ogg"

if [ ! -f "$SOM_LIGAR" ]; then
    SOM_LIGAR="/usr/share/sounds/freedesktop/stereo/audio-volume-change.oga"
    SOM_DESLIGAR="/usr/share/sounds/freedesktop/stereo/dialog-information.oga"
fi

if [ -f "$TRAVA" ]; then
    rm "$TRAVA"

    pw-play "$SOM_LIGAR" --volume=0.6 2>/dev/null &

    notify-send -a "$APP_NAME" $TEMPO_EXIBICAO $SYNC_TAG \
        "Rádio Low-Fi Ligada" \
        --icon=media-playback-start \
        --urgency=low
else
    touch "$TRAVA"

    # Toca o som de desativar
    pw-play "$SOM_DESLIGAR" --volume=0.5 2>/dev/null &

    notify-send -a "$APP_NAME" $TEMPO_EXIBICAO $SYNC_TAG \
        "Rádio Low-Fi Desligada" \
        --icon=media-playback-pause \
        --urgency=low
fi