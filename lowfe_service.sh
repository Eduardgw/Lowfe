#!/bin/sh

VOLUME_MAX=70
TRAVA_MANUAL="$HOME/.config/mpd/manual_pause"

PASSO_RAPIDO=5
VEL_RAPIDA=0.10

PASSO_LENTO=2
VEL_LENTA=0.20

systemctl --user start mpd

mpc -q clear
mpc -q update
mpc -q add Low-FI/
mpc -q repeat on
mpc -q random on
mpc -q volume 0

CONTADOR_SILENCIO=0
CONTADOR_ATIVIDADE_EXTERNA=0
LOFI_TOCANDO=0
TEMPO_SLEEP=2
LOFI_FOI_RESETADO=0

fade_out_and_pause() {
    PASSO=$1
    VEL=$2

    VOL_ATUAL=$(mpc volume | awk '{print $2}' | tr -d '%')
    [ -z "$VOL_ATUAL" ] && VOL_ATUAL=$VOLUME_MAX

    while [ "$VOL_ATUAL" -gt 0 ]; do
        VOL_ATUAL=$((VOL_ATUAL - PASSO))
        [ "$VOL_ATUAL" -lt 0 ] && VOL_ATUAL=0

        mpc -q volume "$VOL_ATUAL"
        sleep "$VEL"
    done

    mpc -q pause
}

play_and_fade_in() {
    PASSO=$1
    VEL=$2

    mpc -q volume 0
    mpc -q play

    VOL_ATUAL=0

    while [ "$VOL_ATUAL" -lt "$VOLUME_MAX" ]; do
        VOL_ATUAL=$((VOL_ATUAL + PASSO))
        [ "$VOL_ATUAL" -gt "$VOLUME_MAX" ] && VOL_ATUAL=$VOLUME_MAX

        mpc -q volume "$VOL_ATUAL"
        sleep "$VEL"
    done
}

encerrar_servico() {
    echo "<5>Sinal de encerramento recebido. Limpando processos..."

    if [ "$LOFI_TOCANDO" -eq 1 ]; then
        fade_out_and_pause "$PASSO_RAPIDO" "$VEL_RAPIDA"
    fi

    systemctl --user stop mpd
    exit 0
}

trap 'encerrar_servico' INT TERM

echo "<6>Servico de Radio Low-Fi Iniciado com Sucesso."

while true; do

    TELA_BLOQUEADA=$(
        qdbus6 org.freedesktop.ScreenSaver \
            /org/freedesktop/ScreenSaver \
            org.freedesktop.ScreenSaver.GetActive 2>/dev/null
    )

    if [ "$TELA_BLOQUEADA" = "true" ]; then
        if [ "$LOFI_TOCANDO" -eq 1 ]; then
            echo "<6>Tela de bloqueio ativa detectada. Aplicando fade-out lento."
            fade_out_and_pause "$PASSO_LENTO" "$VEL_LENTA"
            LOFI_TOCANDO=0
        fi

        sleep 3
        continue
    fi

    if [ -f "$TRAVA_MANUAL" ]; then
        if [ "$LOFI_TOCANDO" -eq 1 ]; then
            echo "<6>Pausa manual detectada. Aplicando fade-out lento."
            fade_out_and_pause "$PASSO_LENTO" "$VEL_LENTA"
            LOFI_TOCANDO=0
        fi

        sleep 5
        continue
    fi

    AUDIO_REAL=$(
        wpctl status | awk '
            /[0-9]+\./ && !/output_|input_|monitor_/ {
                current_app = $2
            }

            />/ && /\[active\]/ {
                if (current_app != "plasmashell" &&
                    current_app != "kwin_wayland" &&
                    current_app != "cava" &&
                    current_app != "mpd" &&
                    current_app != "Music" &&
                    current_app != "KWin" &&
                    current_app != "Konsole" &&
                    current_app != "libcanberra" &&
                    current_app != "ZapZap" &&
                    current_app != "Music Player Daemon") {
                    print current_app
                }
            }
        '
    )

    if [ -n "$AUDIO_REAL" ]; then
        APP_ATIVO=$(echo "$AUDIO_REAL" | head -n 1)
        CONTADOR_SILENCIO=0

        if [ "$LOFI_FOI_RESETADO" -eq 0 ]; then
            CONTADOR_ATIVIDADE_EXTERNA=$((CONTADOR_ATIVIDADE_EXTERNA + 1))
        fi

        if [ "$LOFI_TOCANDO" -eq 1 ]; then
            echo "<6>Audio externo detectado ($APP_ATIVO). Parando Low-Fi de forma rapida."
            fade_out_and_pause "$PASSO_RAPIDO" "$VEL_RAPIDA"
            LOFI_TOCANDO=0
            TEMPO_SLEEP=2
            LOFI_FOI_RESETADO=0
        fi

        if [ "$LOFI_TOCANDO" -eq 1 ]; then
            LIMITE_ATIVIDADE=20
        else
            LIMITE_ATIVIDADE=20
        fi

        if [ "$CONTADOR_ATIVIDADE_EXTERNA" -ge "$LIMITE_ATIVIDADE" ] &&
           [ "$LOFI_FOI_RESETADO" -eq 0 ]; then

            echo "<5>Uso longo de audio detectado ($APP_ATIVO). Resetando player."

            mpc -q next
            mpc -q stop

            CONTADOR_ATIVIDADE_EXTERNA=0
            LOFI_FOI_RESETADO=1
        fi

    else
        CONTADOR_ATIVIDADE_EXTERNA=0

        if [ "$LOFI_TOCANDO" -eq 0 ]; then
            CONTADOR_SILENCIO=$((CONTADOR_SILENCIO + 1))

            if [ "$CONTADOR_SILENCIO" -eq 3 ]; then
                echo "<6>Sistema em silencio detectado. Ativando Low-Fi."


                play_and_fade_in "$PASSO_RAPIDO" "$VEL_RAPIDA"

                LOFI_TOCANDO=1
                CONTADOR_SILENCIO=0
                LOFI_FOI_RESETADO=0
                TEMPO_SLEEP=1
            fi
        fi
    fi

    sleep "$TEMPO_SLEEP"
done