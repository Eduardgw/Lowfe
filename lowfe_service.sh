#!/bin/sh


VOLUME_MAX=60
TRAVA_MANUAL="$HOME/.config/mpd/manual_pause"

PASSO_RAPIDO=5
VEL_RAPIDA=0.10
PASSO_LENTO=2
VEL_LENTA=0.20

: "${ATRASO_SILENCIO:=5}"
: "${LIMITE_ATIVIDADE:=160}"
: "${ATRASO_OCULTAR:=0.5}"
: "${ATRASO_OCULTAR_AUDIO:=14}"
: "${DEBOUNCE:=0.4}"
: "${ESPERA_PIPEWIRE:=24}"
: "${MPRIS_IGNORAR:=mpd firefox* plasma-browser-integration mpd.* chromium.* playerctld Dolphin}"

log() { LOG_N=$1; LOG_C=$2; shift 2; printf '<%s>[%s] %s\n' "$LOG_N" "$LOG_C" "$*"; }

umask 077
: "${XDG_RUNTIME_DIR:=/run/user/$(id -u)}"
ESTADO_DIR="$XDG_RUNTIME_DIR/lofi-radio"
ESTADO="$ESTADO_DIR/state"
EVENTOS="$ESTADO_DIR/eventos"
MPRIS_PREFIXO="org.mpris.MediaPlayer2."
NL='
'

mkdir -p "$ESTADO_DIR"
rm -f "$ESTADO" "$ESTADO.tmp" "$EVENTOS" "$ESTADO_DIR"/cover_*

mkfifo "$EVENTOS" || { log 3 inicio "nao foi possivel criar o canal de eventos"; exit 1; }
exec 3<>"$EVENTOS"
rm -f "$EVENTOS"

log 6 inicio "pid=$$ silencio=${ATRASO_SILENCIO}s uso_longo=${LIMITE_ATIVIDADE}s mpris_ignorar=[$MPRIS_IGNORAR]"

systemctl --user start mpd || log 3 mpd "falha ao iniciar o servico mpd"

mpc -q stop volume 0 clear repeat on random on update
if mpc -q add Low-FI/; then
    log 6 mpd "playlist carregada: $(mpc -f '' playlist 2>/dev/null | wc -l) faixas"
else
    log 3 mpd "falha ao adicionar Low-FI/ (a pasta existe na biblioteca do MPD?)"
fi

aguardar_pipewire() {
    command -v wpctl >/dev/null 2>&1 || return
    ESPERA=0
    while [ -z "$(wpctl status 2>/dev/null)" ]; do
        if [ "$ESPERA" -ge "$ESPERA_PIPEWIRE" ]; then
            log 4 audio "PipeWire nao respondeu em ${ESPERA_PIPEWIRE}s; seguindo mesmo assim"
            return
        fi
        sleep 1
        ESPERA=$((ESPERA + 1))
    done
    [ "$ESPERA" -eq 0 ] || log 6 audio "PipeWire pronto apos ${ESPERA}s"
}
aguardar_pipewire

LOFI_TOCANDO=0
LOFI_FOI_RESETADO=0
EXTERNO_ATIVO=0
TELA_BLOQ=0
TRAVA_ATIVA=0
TRAVA_OCULTA=0
AUDIO_OCULTO=0
AUDIO_REAL=""
AUDIO_FONTE=""
APP_ATIVO=""
MPRIS_LISTA=""
PW_FALHA=0
MPD_DIVERGE=0
SIL_ARMADO=0
GEN_SIL=0
GEN_LONGO=0
GEN_OCULTAR=0
GEN_OCULTAR_AUDIO=0
AVAL_PENDENTE=0
PW_PENDENTE=0
ULTIMO_PUBLICADO=""
ULTIMA_FAIXA=""
CAPA_ATUAL=""
CAPA_ANTIGA=""
CAPA_N=0
POLL_AUDIO=0
POLL_TRAVA=0

extrair_capa() {
    ULTIMA_FAIXA=$1
    CAPA_N=$((CAPA_N + 1))
    NOVA="$ESTADO_DIR/cover_$CAPA_N"
    # Nome incremental evita cache de textura no QML
    mpc readpicture "$1" > "$NOVA" 2>/dev/null
    [ -s "$NOVA" ] || mpc albumart "$1" > "$NOVA" 2>/dev/null
    CAPA_ANTIGA=$CAPA_ATUAL
    if [ -s "$NOVA" ]; then
        CAPA_ATUAL=$NOVA
    else
        rm -f "$NOVA"
        CAPA_ATUAL=""
    fi
}

publicar_estado() {
    OUT=$(mpc -f '%artist%@@%title%@@%album%@@%file%' status 2>/dev/null)
    L1=${OUT%%"$NL"*}
    REST=${OUT#*"$NL"}
    [ "$REST" = "$OUT" ] && REST=""
    L2=${REST%%"$NL"*}

    case $L2 in
        "[playing]"*) STATUS=playing ;;
        "[paused]"*)  STATUS=paused ;;
        *)            STATUS=stopped ;;
    esac

    if [ "$LOFI_TOCANDO" -eq 1 ] && [ "$STATUS" != "playing" ]; then
        if [ "$MPD_DIVERGE" -eq 0 ]; then
            MPD_DIVERGE=1
            ERRO=${OUT#*ERROR:}
            [ "$ERRO" = "$OUT" ] && ERRO=""
            ERRO=${ERRO%%"$NL"*}
            log 4 lofi "MPD ficou $STATUS sem comando do script${ERRO:+. Erro:$ERRO}"
        fi
    else
        MPD_DIVERGE=0
    fi

    ARTISTA=""
    TITULO=""
    ALBUM=""
    if [ "$STATUS" != "stopped" ]; then
        R=$L1
        ARTISTA=${R%%@@*}; R=${R#*@@}
        TITULO=${R%%@@*};  R=${R#*@@}
        ALBUM=${R%%@@*};   ARQ=${R#*@@}
        [ -n "$ARQ" ] && [ "$ARQ" != "$ULTIMA_FAIXA" ] && extrair_capa "$ARQ"
    fi

    LINHA="$STATUS@@$ARTISTA@@$TITULO@@$ALBUM@@$CAPA_ATUAL"
    [ "$LINHA" = "$ULTIMO_PUBLICADO" ] && return

    printf '%s\n' "$LINHA" > "$ESTADO.tmp" && mv -f "$ESTADO.tmp" "$ESTADO" || return
    ULTIMO_PUBLICADO=$LINHA
    log 6 widget "$STATUS | ${ARTISTA:--} - ${TITULO:--} | capa=${CAPA_ATUAL##*/}"

    [ -n "$CAPA_ANTIGA" ] && { rm -f "$CAPA_ANTIGA"; CAPA_ANTIGA=""; }
}

ocultar_widget() {
    [ -n "$ULTIMO_PUBLICADO" ] || return
    : > "$ESTADO"
    rm -f "$CAPA_ATUAL" "$CAPA_ANTIGA"
    CAPA_ATUAL=""
    CAPA_ANTIGA=""
    ULTIMA_FAIXA=""
    ULTIMO_PUBLICADO=""
    log 6 widget "OCULTO: $1"
}

publicar_se_visivel() {
    [ "$TRAVA_OCULTA" -eq 0 ] && [ "$AUDIO_OCULTO" -eq 0 ] && [ -z "$MPRIS_LISTA" ] && publicar_estado
}

# Timer geracional: incrementa GEN_* para invalidar timers pendentes sem kill
timer() { ( sleep "$2"; echo "T $1 $3" >&3 ) & }

armar_silencio() {
    [ "$SIL_ARMADO" -eq 0 ] || return
    SIL_ARMADO=1
    GEN_SIL=$((GEN_SIL + 1))
    timer sil "$ATRASO_SILENCIO" "$GEN_SIL"
}

cancelar_silencio() {
    SIL_ARMADO=0
    GEN_SIL=$((GEN_SIL + 1))
}

avaliar_audio() {
    AUDIO_REAL=$(
        wpctl status 2>/dev/null | awk '
            BEGIN {
                n = split("plasmashell kwin_wayland cava mpd Music KWin Konsole libcanberra ZapZap Sistema System", lista, " ")
                for (i = 1; i <= n; i++) ignorar[lista[i]] = 1
            }
            /[0-9]+\./ && !/output_|input_|monitor_/ { current_app = $2 }
            />/ && /\[active\]/ {
                if (current_app != "" && !(current_app in ignorar)) {
                    print current_app
                    exit
                }
            }
            END { if (NR == 0) print "@@SEM_PIPEWIRE@@" }
        '
    )
    if [ "$AUDIO_REAL" = "@@SEM_PIPEWIRE@@" ]; then
        AUDIO_REAL=""
        AUDIO_FONTE=indisponivel
        if [ "$PW_FALHA" -eq 0 ]; then
            PW_FALHA=1
            log 4 audio "wpctl sem resposta (PipeWire indisponivel); nova tentativa a cada 5s"
        fi
        return
    fi
    [ "$PW_FALHA" -eq 1 ] && { PW_FALHA=0; log 6 audio "PipeWire voltou a responder"; }
    AUDIO_FONTE=audio
}

fade_out_and_pause() {
    PASSO=$1
    VEL=$2
    VOL_ATUAL=$(mpc status '%volume%' 2>/dev/null)
    VOL_ATUAL=${VOL_ATUAL%"%"}
    case $VOL_ATUAL in ''|*[!0-9]*) VOL_ATUAL=$VOLUME_MAX ;; esac

    while [ "$VOL_ATUAL" -gt 0 ]; do
        VOL_ATUAL=$((VOL_ATUAL - PASSO))
        [ "$VOL_ATUAL" -lt 0 ] && VOL_ATUAL=0
        mpc -q volume "$VOL_ATUAL"
        sleep "$VEL"
    done
    mpc -q pause || log 3 mpd "mpc pause falhou"
}

play_and_fade_in() {
    PASSO=$1
    VEL=$2
    mpc -q volume 0
    sleep 0.05
    mpc -q play || log 3 mpd "mpc play falhou"

    VOL_ATUAL=0
    while [ "$VOL_ATUAL" -lt "$VOLUME_MAX" ]; do
        VOL_ATUAL=$((VOL_ATUAL + PASSO))
        [ "$VOL_ATUAL" -gt "$VOLUME_MAX" ] && VOL_ATUAL=$VOLUME_MAX
        mpc -q volume "$VOL_ATUAL"
        sleep "$VEL"
    done
}

bloqueado() { [ "$TELA_BLOQ" -eq 1 ] || [ "$TRAVA_ATIVA" -eq 1 ]; }

bloquear() {
    cancelar_silencio
    GEN_LONGO=$((GEN_LONGO + 1))
    EXTERNO_ATIVO=0
}

parar_lofi_lento() {
    [ "$LOFI_TOCANDO" -eq 1 ] || return
    log 6 lofi "parando (fade lento): $1"
    fade_out_and_pause "$PASSO_LENTO" "$VEL_LENTA"
    LOFI_TOCANDO=0
}

reavaliar() {
    bloqueado && return

    if [ -n "$MPRIS_LISTA" ]; then
        P=${MPRIS_LISTA# }
        P=${P%% *}
        AUDIO_REAL="mpris:${P#"$MPRIS_PREFIXO"}"
    else
        avaliar_audio
        if [ "$AUDIO_FONTE" = "indisponivel" ]; then
            [ "$PW_PENDENTE" -eq 0 ] && { PW_PENDENTE=1; timer pw 5 0; }
            return
        fi
    fi

    if [ -n "$AUDIO_REAL" ]; then
        APP_ATIVO=$AUDIO_REAL
        cancelar_silencio
        [ "$EXTERNO_ATIVO" -eq 0 ] || return
        EXTERNO_ATIVO=1
        log 6 audio "atividade externa INICIOU: $APP_ATIVO"

        if [ "$LOFI_TOCANDO" -eq 1 ]; then
            log 6 lofi "parando (fade rapido): $APP_ATIVO"
            fade_out_and_pause "$PASSO_RAPIDO" "$VEL_RAPIDA"
            LOFI_TOCANDO=0
            LOFI_FOI_RESETADO=0
        fi
        if [ "$AUDIO_OCULTO" -eq 0 ]; then
            GEN_OCULTAR_AUDIO=$((GEN_OCULTAR_AUDIO + 1))
            timer ocultaraudio "$ATRASO_OCULTAR_AUDIO" "$GEN_OCULTAR_AUDIO"
        fi
        if [ "$LOFI_FOI_RESETADO" -eq 0 ]; then
            GEN_LONGO=$((GEN_LONGO + 1))
            timer longo "$LIMITE_ATIVIDADE" "$GEN_LONGO"
        fi
    else
        if [ "$EXTERNO_ATIVO" -eq 1 ]; then
            EXTERNO_ATIVO=0
            GEN_LONGO=$((GEN_LONGO + 1))
            log 6 audio "atividade externa TERMINOU ($APP_ATIVO)"
        fi
        [ "$LOFI_TOCANDO" -eq 0 ] && armar_silencio
    fi
}

tratar_silencio() {
    SIL_ARMADO=0
    bloqueado && return
    [ "$LOFI_TOCANDO" -eq 0 ] || return

    AUDIO_OCULTO=0
    GEN_OCULTAR_AUDIO=$((GEN_OCULTAR_AUDIO + 1))
    LOFI_TOCANDO=1
    LOFI_FOI_RESETADO=0
    EXTERNO_ATIVO=0
    MPD_DIVERGE=0
    log 6 lofi "silencio de ${ATRASO_SILENCIO}s: ligando (fade-in)"
    play_and_fade_in "$PASSO_RAPIDO" "$VEL_RAPIDA"
    publicar_se_visivel
}

tratar_uso_longo() {
    [ "$EXTERNO_ATIVO" -eq 1 ] && [ "$LOFI_FOI_RESETADO" -eq 0 ] || return
    bloqueado && return
    log 5 uso_longo "atividade externa ha ${LIMITE_ATIVIDADE}s ($APP_ATIVO): resetando player"
    mpc -q next stop
    LOFI_FOI_RESETADO=1
}

tratar_ocultar_audio() {
    [ "$EXTERNO_ATIVO" -eq 1 ] || return
    AUDIO_OCULTO=1
    ocultar_widget "atividade externa ha ${ATRASO_OCULTAR_AUDIO}s ($APP_ATIVO)"
}

tratar_trava() {
    if [ -f "$TRAVA_MANUAL" ]; then
        [ "$TRAVA_ATIVA" -eq 0 ] || return
        TRAVA_ATIVA=1
        log 6 trava "pausa manual ATIVADA"
        GEN_OCULTAR=$((GEN_OCULTAR + 1))
        timer ocultar "$ATRASO_OCULTAR" "$GEN_OCULTAR"
        bloquear
        parar_lofi_lento "pausa manual"
        publicar_se_visivel
    else
        [ "$TRAVA_ATIVA" -eq 1 ] || return
        TRAVA_ATIVA=0
        TRAVA_OCULTA=0
        GEN_OCULTAR=$((GEN_OCULTAR + 1))
        log 6 trava "pausa manual REMOVIDA"
        publicar_se_visivel
        reavaliar
    fi
}

tratar_ocultar_trava() {
    [ -f "$TRAVA_MANUAL" ] || return
    TRAVA_OCULTA=1
    ocultar_widget "pausa manual ha mais de ${ATRASO_OCULTAR}s"
}

tela_mudou() {
    if [ "$1" -eq 1 ]; then
        [ "$TELA_BLOQ" -eq 0 ] || return
        TELA_BLOQ=1
        log 6 tela "BLOQUEADA"
        bloquear
        parar_lofi_lento "tela bloqueada"
    else
        [ "$TELA_BLOQ" -eq 1 ] || return
        TELA_BLOQ=0
        log 6 tela "desbloqueada"
        publicar_se_visivel
        reavaliar
    fi
}

mpris_ignorado() {
    set -f
    for PAD in $MPRIS_IGNORAR; do
        case $1 in
            $PAD) set +f; return 0 ;;
        esac
    done
    set +f
    return 1
}

mpris_add() {
    mpris_ignorado "${1#"$MPRIS_PREFIXO"}" && return
    case " $MPRIS_LISTA " in *" $1 "*) return ;; esac
    MPRIS_LISTA="$MPRIS_LISTA $1"
    AUDIO_OCULTO=1
    GEN_OCULTAR_AUDIO=$((GEN_OCULTAR_AUDIO + 1))
    log 6 mpris "registrado: ${1#"$MPRIS_PREFIXO"}"
    ocultar_widget "MPRIS registrado"
    reavaliar
}

mpris_del() {
    case " $MPRIS_LISTA " in *" $1 "*) ;; *) return ;; esac
    LISTA_NOVA=""
    for PAD in $MPRIS_LISTA; do
        [ "$PAD" = "$1" ] || LISTA_NOVA="$LISTA_NOVA $PAD"
    done
    MPRIS_LISTA=$LISTA_NOVA
    log 6 mpris "removido: ${1#"$MPRIS_PREFIXO"}"
    [ -n "$MPRIS_LISTA" ] || reavaliar
}

poll_audio() {
    [ "$POLL_AUDIO" -eq 0 ] || return
    POLL_AUDIO=1
    log 4 monitor "audio: sem pactl, usando polling de 2s"
    ( while sleep 2; do echo A >&3; done ) &
}

poll_trava() {
    [ "$POLL_TRAVA" -eq 0 ] || return
    POLL_TRAVA=1
    log 4 monitor "trava: sem inotifywait, usando polling de 2s"
    (
        ULT=0; [ -f "$TRAVA_MANUAL" ] && ULT=1
        while sleep 2; do
            NOVO=0; [ -f "$TRAVA_MANUAL" ] && NOVO=1
            [ "$NOVO" -ne "$ULT" ] && { ULT=$NOVO; echo F >&3; }
        done
    ) &
}

iniciar_monitor_audio() {
    if command -v pactl >/dev/null 2>&1; then
        (
            pactl subscribe 2>/dev/null |
            while IFS= read -r LINHA; do
                case $LINHA in *sink-input*) echo A >&3 ;; esac
            done
            echo AMORTO >&3
        ) &
    else
        poll_audio
    fi
}

iniciar_monitor_dbus() {
    if ! command -v dbus-monitor >/dev/null 2>&1; then
        log 4 monitor "dbus-monitor ausente: MPRIS e tela nao serao acompanhados"
        return
    fi
    (
        K=0
        dbus-monitor --session \
            "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0namespace='org.mpris.MediaPlayer2'" \
            "type='signal',interface='org.freedesktop.ScreenSaver',member='ActiveChanged'" \
            2>/dev/null |
        while IFS= read -r LINHA; do
            case $LINHA in
                *member=NameOwnerChanged*) K=1 ;;
                *"boolean true"*)  echo L1 >&3 ;;
                *"boolean false"*) echo L0 >&3 ;;
                *'string "'*)
                    V=${LINHA#*\"}
                    V=${V%\"*}
                    if [ "$K" -eq 1 ]; then
                        NM=$V; K=2
                    elif [ "$K" -eq 2 ]; then
                        ANT=$V; K=3
                    elif [ "$K" -eq 3 ]; then
                        K=0
                        case $NM in
                            "$MPRIS_PREFIXO"*)
                                if [ -z "$V" ]; then
                                    echo "P- $NM" >&3
                                elif [ -z "$ANT" ]; then
                                    echo "P+ $NM" >&3
                                fi
                                ;;
                        esac
                    fi
                    ;;
            esac
        done
        echo DBMORTO >&3
    ) &
}

iniciar_monitor_trava() {
    DIR_TRAVA=${TRAVA_MANUAL%/*}
    NOME_TRAVA=${TRAVA_MANUAL##*/}
    if command -v inotifywait >/dev/null 2>&1 && [ -d "$DIR_TRAVA" ]; then
        (
            inotifywait -m -q -e create -e delete -e moved_to -e moved_from \
                --format '%f' "$DIR_TRAVA" 2>/dev/null |
            while IFS= read -r LINHA; do
                [ "$LINHA" = "$NOME_TRAVA" ] && echo F >&3
            done
            echo FMORTO >&3
        ) &
    else
        poll_trava
    fi
}

iniciar_monitor_mpd() {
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

coletar_children() {
    set -- $(pgrep -P "$1" 2>/dev/null)
    while [ $# -gt 0 ]; do
        LISTA_PIDS="$LISTA_PIDS $1"
        coletar_children "$1"
        shift
    done
}

encerrar_servico() {
    trap '' INT TERM
    IFS=" $NL" # restaura IFS caso o sinal interrompa o read com IFS customizado
    log 5 encerrar "sinal recebido; encerrando"

    if command -v pgrep >/dev/null 2>&1; then
        LISTA_PIDS=""
        coletar_children $$
        [ -n "$LISTA_PIDS" ] && kill $LISTA_PIDS 2>/dev/null
    fi

    : > "$ESTADO"
    [ "$LOFI_TOCANDO" -eq 1 ] && fade_out_and_pause "$PASSO_RAPIDO" "$VEL_RAPIDA"
    rm -rf "$ESTADO_DIR"
    systemctl --user stop mpd
    exit 0
}

trap 'encerrar_servico' INT TERM

iniciar_monitor_audio
iniciar_monitor_dbus
iniciar_monitor_trava
iniciar_monitor_mpd

log 6 inicio "servico iniciado"

case $(busctl --user call org.freedesktop.ScreenSaver /org/freedesktop/ScreenSaver \
    org.freedesktop.ScreenSaver GetActive 2>/dev/null) in
    "b true"*) tela_mudou 1 ;;
esac

for NOME in $(busctl --user --no-legend --no-pager list 2>/dev/null |
    awk '$1 ~ /^org\.mpris\.MediaPlayer2\./ { print $1 }'); do
    mpris_add "$NOME"
done

if [ -f "$TRAVA_MANUAL" ]; then
    tratar_trava
else
    publicar_se_visivel
    reavaliar
fi

FALHAS_LEITURA=0
while :; do
    if ! IFS=' ' read -r EV ARG1 ARG2 <&3; then
        FALHAS_LEITURA=$((FALHAS_LEITURA + 1))
        [ "$FALHAS_LEITURA" -gt 5 ] && { log 3 evento "falha repetida ao ler eventos"; encerrar_servico; }
        continue
    fi
    FALHAS_LEITURA=0

    case $EV in
        A)
            if [ -z "$MPRIS_LISTA" ] && [ "$AVAL_PENDENTE" -eq 0 ]; then
                AVAL_PENDENTE=1
                timer aval "$DEBOUNCE" 0
            fi
            ;;
        M)       publicar_se_visivel ;;
        F)       tratar_trava ;;
        L1)      tela_mudou 1 ;;
        L0)      tela_mudou 0 ;;
        P+)      mpris_add "$ARG1" ;;
        P-)      mpris_del "$ARG1" ;;
        AMORTO)  log 4 monitor "pactl encerrou"; poll_audio ;;
        FMORTO)  log 4 monitor "inotifywait encerrou"; poll_trava ;;
        DBMORTO) log 4 monitor "dbus-monitor encerrou: MPRIS e tela sem acompanhamento" ;;
        T)
            case $ARG1 in
                aval)         AVAL_PENDENTE=0; reavaliar ;;
                pw)           PW_PENDENTE=0; reavaliar ;;
                sil)          [ "$ARG2" = "$GEN_SIL" ] && tratar_silencio ;;
                longo)        [ "$ARG2" = "$GEN_LONGO" ] && tratar_uso_longo ;;
                ocultar)      [ "$ARG2" = "$GEN_OCULTAR" ] && tratar_ocultar_trava ;;
                ocultaraudio) [ "$ARG2" = "$GEN_OCULTAR_AUDIO" ] && tratar_ocultar_audio ;;
            esac
            ;;
    esac
done
