import QtQuick
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid
import org.kde.kirigami as Kirigami
import org.kde.plasma.private.mpris as Mpris
import org.kde.plasma.plasma5support as Plasma5Support


PlasmoidItem {
    id: widget

    // Visível quando há lofi tocando (ou, opcionalmente, sempre) e também quando o serviço precisa de setup
    function computeStatus() {
        return (showWhenNoMedia || player.ready || player.showSetup) ? PlasmaCore.Types.ActiveStatus : PlasmaCore.Types.HiddenStatus
    }

    Plasmoid.status: computeStatus()
    Plasmoid.backgroundHints: plasmoid.configuration.desktopWidgetBg

    readonly property int formFactor: Plasmoid.formFactor
    readonly property int location: Plasmoid.location
    readonly property bool showWhenNoMedia: plasmoid.configuration.showWhenNoMedia
    readonly property bool hidePlayerControlBinds: plasmoid.configuration.hidePlayerControlBindsInHoverTooltip

    readonly property font baseFont: plasmoid.configuration.useCustomFont ? plasmoid.configuration.customFont : Kirigami.Theme.defaultFont

    toolTipTextFormat: Text.PlainText
    toolTipMainText: player.showSetup ? player.identity : (player.playbackStatus > Mpris.PlaybackStatus.Stopped ? player.title : i18n("No media playing"))
    toolTipSubText: {
        if (player.showSetup) {
            return player.setupMessage
        }
        let text = player.artists ? i18nc("%1 is the media artist/author and %2 is the player name", "by %1 (%2)", player.artists, player.identity)
            : i18nc("%1 is the player name", "%1", player.identity)
        if(!hidePlayerControlBinds){
            text += "\n" + (player.playbackStatus === Mpris.PlaybackStatus.Playing ? i18n("Middle-click to pause") : i18n("Middle-click to play"))
        }
        return text
    }

    onShowWhenNoMediaChanged: {
        Plasmoid.status = computeStatus()
    }

    Plasma5Support.DataSource {
        id: iconInstaller
        engine: "executable"
        connectedSources: []

        onNewData: function(source, data) {
            disconnectSource(source)
        }
    }

    Component.onCompleted: {
        const iconSrc = Qt.resolvedUrl("../icons/lowfe.svg").toString().replace(/^file:\/\//, "")
        const cmd = `mkdir -p "$HOME/.local/share/icons/hicolor/scalable/apps" && cp -u "${iconSrc}" "$HOME/.local/share/icons/hicolor/scalable/apps/lowfe.svg"`
        iconInstaller.connectSource(cmd)
    }

    Player {
        id: player

        onReadyChanged: {
            Plasmoid.status = widget.computeStatus()
            console.debug(`Player ready changed: ${player.ready} -> plasmoid status changed: ${Plasmoid.status}`)
        }

        onShowSetupChanged: {
            Plasmoid.status = widget.computeStatus()
        }
    }

    compactRepresentation: Compact {}
    fullRepresentation: Full {}
}