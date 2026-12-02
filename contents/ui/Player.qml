import QtQuick 2.15
import org.kde.plasma.plasma5support as P5Support
import org.kde.plasma.private.mpris as Mpris
import "./components"

QtObject {
    id: root

    property bool ready: false
    property string artists: ""
    property string title: ""
    property string album: ""
    property string artUrl: ""
    property int playbackStatus: Mpris.PlaybackStatus.Unknown

    readonly property string identity: "Lowfe"

    readonly property bool canGoNext: ready
    readonly property bool canPlay: ready
    readonly property bool canPause: ready

    // Ponte com o CLI e com o serviço (instalação, status, configuração)
    property var service: LowfeService { pollInterval: 5000 }

    // --- Primeiro uso / problemas: o widget só fica visível sem mídia quando algo precisa de ação ---
    readonly property bool showSetup: (service.needsSetup || service.indexing || service.emptyLibrary) && !ready
    readonly property string setupTitle: service.indexing ? i18n("Lowfe: indexing library…") : i18n("Lowfe: set up needed")
    readonly property string setupMessage: {
        switch (true) {
        case service.unit === "error":
            return i18n("The Lowfe helper script could not be run.");
        case service.unit === "absent":
            return i18n("The Lowfe background service is not set up yet. It plays lofi on its own when nothing else is playing.");
        case service.unit === "stale":
            return i18n("The Lowfe service needs to be updated.");
        case service.music === "missing":
            return i18n("Music folder not found: %1", service.musicDir);
        case service.music === "empty":
            return i18n("The music folder is empty: %1", service.musicDir);
        case service.emptyLibrary:
            return i18n("No playable tracks were found in %1.", service.musicDir);
        case service.indexing:
            return i18n("Indexing your music library… %1 tracks found so far. The first time can take a while.", service.indexedCount);
        case service.service === "failed":
            return i18n("The Lowfe service failed to start.");
        default:
            return "";
        }
    }
    // ação do botão principal ("" = nenhuma: o problema se resolve nas configurações)
    readonly property string setupActionLabel: {
        if (service.unit === "absent") return i18n("Enable Lowfe");
        if (service.unit === "stale") return i18n("Update service");
        if (service.unit === "ok" && service.music === "ok" && service.service === "failed") return i18n("Restart service");
        return "";
    }
    function runSetup() { service.setup(); }

    function parse(out) {
        const line = (out || "").trim();
        if (!line) { ready = false; return; }
        const p = line.split("@@");   // estado, artista, titulo, album, capa
        playbackStatus = p[0] === "playing" ? Mpris.PlaybackStatus.Playing
        : p[0] === "paused"  ? Mpris.PlaybackStatus.Paused
        : Mpris.PlaybackStatus.Stopped;
        artists = p[1] || "";
        title   = p[2] || "";
        album   = p[3] || "";
        artUrl  = p[4] ? "file://" + p[4] : "";
        ready = !!(title || artists || album);
    }

    // Contrato com o daemon (ver lowfe-common.sh): $XDG_RUNTIME_DIR/lowfe/state
    property var poller: P5Support.DataSource {
        engine: "executable"
        interval: 1000
        connectedSources: ['cat "$XDG_RUNTIME_DIR/lowfe/state" 2>/dev/null']
        onNewData: (source, data) => root.parse(data["stdout"])
    }

    // "Pausar" = desligar o modo automático (trava); "tocar" = religá-lo. Quem decide é o CLI.
    function playPause() {
        service.run(playbackStatus === Mpris.PlaybackStatus.Playing ? "off --quiet" : "on --quiet");
    }
    function next() { service.run("next"); }
}
