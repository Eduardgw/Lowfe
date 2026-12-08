import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import QtQuick.Dialogs as QtDialogs
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM
import "../components"

KCM.SimpleKCM {
    id: page

    LowfeService {
        id: lowfe
        pollInterval: 5000
        Component.onCompleted: loadConfig()
    }

    property int cfg_serviceRevision
    property int cfg_serviceRevisionDefault: 0
    property alias cfg_pauseOnFullscreen: pauseOnFullscreen.checked

    signal configurationChanged

    function touch() {
        cfg_serviceRevision += 1;
        configurationChanged();
    }
    function saveConfig() {
        save();
    }

    // Helper to convert decimal
    function toDeci(val, fallback) {
        const n = parseFloat(val);
        return isNaN(n) ? fallback : Math.round(n * 10);
    }
    function fromDeci(val) {
        return (val / 10).toFixed(1).replace(/\.0$/, "");
    }

    readonly property string statusText: {
        if (!lowfe.known)
            return i18n("Checking…");
        switch (lowfe.unit) {
        case "absent":
            return i18n("Not set up");
        case "stale":
            return i18n("Needs an update");
        case "error":
            return i18n("The helper script could not be run");
        }
        switch (lowfe.service) {
        case "active":
            return i18n("Running");
        case "failed":
            return i18n("Failed");
        case "inactive":
            return i18n("Stopped");
        }
        return lowfe.service;
    }

    Connections {
        target: lowfe
        function onConfigLoaded() {
            musicField.text = lowfe.cfg.MUSIC_DIR || "";
            volumeSpin.value = parseInt(lowfe.cfg.VOLUME_MAX) || 60;
            silenceSpin.value = parseInt(lowfe.cfg.SILENCE_DELAY) || 5;
            outputCombo.currentIndex = Math.max(0, outputCombo.indexOfValue(lowfe.cfg.MPD_OUTPUT));
            audioIgnoreField.text = lowfe.cfg.AUDIO_IGNORE || "";
            mprisIgnoreField.text = lowfe.cfg.MPRIS_IGNORE || "";
            activityLimitSpin.value = parseInt(lowfe.cfg.ACTIVITY_LIMIT) || 160;
            hideDelaySpin.value = page.toDeci(lowfe.cfg.HIDE_DELAY, 5);
            audioHideDelaySpin.value = page.toDeci(lowfe.cfg.AUDIO_HIDE_DELAY, 140);
            debounceSpin.value = page.toDeci(lowfe.cfg.DEBOUNCE, 4);
            pipewireWaitSpin.value = parseInt(lowfe.cfg.PIPEWIRE_WAIT) || 24;
            logLevelCombo.currentIndex = Math.max(0, logLevelCombo.indexOfValue(lowfe.cfg.LOG_LEVEL));
        }
    }

    function save() {
        const wanted = {
            MUSIC_DIR: musicField.text.trim(),
            VOLUME_MAX: String(volumeSpin.value),
            SILENCE_DELAY: String(silenceSpin.value),
            MPD_OUTPUT: String(outputCombo.currentValue),
            AUDIO_IGNORE: audioIgnoreField.text.trim(),
            MPRIS_IGNORE: mprisIgnoreField.text.trim(),
            ACTIVITY_LIMIT: String(activityLimitSpin.value),
            HIDE_DELAY: page.fromDeci(hideDelaySpin.value),
            AUDIO_HIDE_DELAY: page.fromDeci(audioHideDelaySpin.value),
            DEBOUNCE: page.fromDeci(debounceSpin.value),
            PIPEWIRE_WAIT: String(pipewireWaitSpin.value),
            LOG_LEVEL: String(logLevelCombo.currentValue)
        };
        const changed = {};
        for (const key in wanted) {
            if (wanted[key] !== String(lowfe.cfg[key] || ""))
                changed[key] = wanted[key];
        }
        lowfe.saveConfig(changed, ok => lowfe.loadConfig());
    }

    ColumnLayout {
        spacing: Kirigami.Units.largeSpacing

        Kirigami.FormLayout {
            Layout.fillWidth: true

            Kirigami.Separator {
                Kirigami.FormData.isSection: true
                Kirigami.FormData.label: i18n("Service")
            }

            QQC2.Label {
                Kirigami.FormData.label: i18n("Status:")
                text: page.statusText
            }

            RowLayout {
                QQC2.Button {
                    text: lowfe.unit === "ok" ? i18n("Restart") : i18n("Enable")
                    icon.name: "system-run"
                    enabled: !lowfe.busy
                    onClicked: lowfe.setup()
                }
                QQC2.Button {
                    text: i18n("Disable")
                    icon.name: "process-stop"
                    enabled: !lowfe.busy && lowfe.unit !== "absent" && lowfe.unit !== "error"
                    onClicked: lowfe.uninstall()
                }
                QQC2.Button {
                    text: i18n("Diagnose")
                    icon.name: "dialog-information"
                    enabled: !lowfe.busy
                    onClicked: lowfe.diagnose()
                }
                QQC2.Button {
                    text: i18n("Logs")
                    icon.name: "text-x-log"
                    enabled: !lowfe.busy
                    onClicked: lowfe.showLog()
                }
            }

            Kirigami.Separator {
                Kirigami.FormData.isSection: true
                Kirigami.FormData.label: i18n("Music")
            }

            RowLayout {
                Kirigami.FormData.label: i18n("Music folder:")
                QQC2.TextField {
                    id: musicField
                    onTextEdited: page.touch()
                    Layout.fillWidth: true
                    Layout.minimumWidth: Kirigami.Units.gridUnit * 16
                }
                QQC2.Button {
                    icon.name: "folder-open"
                    onClicked: folderDialog.open()
                }
            }

            QQC2.Label {
                text: i18n("All the music inside this folder becomes the radio playlist.")
                font: Kirigami.Theme.smallFont
                opacity: 0.7
            }

            Kirigami.Separator {
                Kirigami.FormData.isSection: true
                Kirigami.FormData.label: i18n("Behaviour")
            }

            QQC2.CheckBox {
                id: pauseOnFullscreen
                Kirigami.FormData.label: i18n("Pause on fullscreen:")
                text: i18n("Pause playback when any window is in fullscreen")
            }

            QQC2.SpinBox {
                id: volumeSpin
                onValueModified: page.touch()
                Kirigami.FormData.label: i18n("Maximum volume:")
                from: 1
                to: 100
                stepSize: 5
                editable: true
                textFromValue: value => value + "%"
                valueFromText: text => parseInt(text) || 60
            }

            QQC2.SpinBox {
                id: silenceSpin
                onValueModified: page.touch()
                Kirigami.FormData.label: i18n("Start after silence of (seconds):")
                from: 1
                to: 600
                editable: true
            }

            QQC2.SpinBox {
                id: activityLimitSpin
                onValueModified: page.touch()
                Kirigami.FormData.label: i18n("Reset track after external audio (seconds):")
                from: 0
                to: 3600
                stepSize: 10
                editable: true
            }

            QQC2.ComboBox {
                id: outputCombo
                onActivated: page.touch()
                Kirigami.FormData.label: i18n("Audio output:")
                textRole: "text"
                valueRole: "value"
                model: [
                    { "text": i18n("Automatic"), "value": "auto" },
                    { "text": "PulseAudio", "value": "pulse" },
                    { "text": "PipeWire", "value": "pipewire" },
                    { "text": "ALSA", "value": "alsa" },
                    { "text": "Null", "value": "null" }
                ]
            }

            QQC2.Label {
                text: i18n("Automatic tries PulseAudio, then PipeWire, then ALSA, skipping outputs that made the player crash.")
                font: Kirigami.Theme.smallFont
                opacity: 0.7
                wrapMode: Text.Wrap
                Layout.fillWidth: true
                Layout.maximumWidth: Kirigami.Units.gridUnit * 24
            }

            QQC2.TextField {
                id: audioIgnoreField
                onTextEdited: page.touch()
                Kirigami.FormData.label: i18n("Ignored audio apps:")
                Layout.fillWidth: true
            }

            QQC2.Label {
                text: i18n("Space-separated names. Sounds from these apps do not stop the radio.")
                font: Kirigami.Theme.smallFont
                opacity: 0.7
            }

            QQC2.TextField {
                id: mprisIgnoreField
                onTextEdited: page.touch()
                Kirigami.FormData.label: i18n("Ignored media players:")
                Layout.fillWidth: true
            }

            Kirigami.Separator {
                Kirigami.FormData.isSection: true
                Kirigami.FormData.label: i18n("Advanced")
            }

            QQC2.CheckBox {
                id: showAdvancedCheck
                text: i18n("Show advanced timing and logging options")
                checked: false
            }

            QQC2.SpinBox {
                id: hideDelaySpin
                visible: showAdvancedCheck.checked
                onValueModified: page.touch()
                Kirigami.FormData.label: i18n("Hide delay on manual pause (seconds):")
                from: 0
                to: 600
                stepSize: 1
                editable: true
                textFromValue: value => (value / 10).toFixed(1)
                valueFromText: text => Math.round((parseFloat(text) || 0) * 10)
            }

            QQC2.SpinBox {
                id: audioHideDelaySpin
                visible: showAdvancedCheck.checked
                onValueModified: page.touch()
                Kirigami.FormData.label: i18n("Hide delay on external audio (seconds):")
                from: 0
                to: 3000
                stepSize: 5
                editable: true
                textFromValue: value => (value / 10).toFixed(1)
                valueFromText: text => Math.round((parseFloat(text) || 0) * 10)
            }

            QQC2.SpinBox {
                id: debounceSpin
                visible: showAdvancedCheck.checked
                onValueModified: page.touch()
                Kirigami.FormData.label: i18n("Audio event debounce (seconds):")
                from: 0
                to: 100
                stepSize: 1
                editable: true
                textFromValue: value => (value / 10).toFixed(1)
                valueFromText: text => Math.round((parseFloat(text) || 0) * 10)
            }

            QQC2.SpinBox {
                id: pipewireWaitSpin
                visible: showAdvancedCheck.checked
                onValueModified: page.touch()
                Kirigami.FormData.label: i18n("PipeWire startup timeout (seconds):")
                from: 1
                to: 120
                editable: true
            }

            QQC2.ComboBox {
                id: logLevelCombo
                visible: showAdvancedCheck.checked
                onActivated: page.touch()
                Kirigami.FormData.label: i18n("Daemon log level:")
                textRole: "text"
                valueRole: "value"
                model: [
                    { "text": i18n("Info (default)"), "value": "info" },
                    { "text": i18n("Debug (verbose)"), "value": "debug" }
                ]
            }

            QQC2.Button {
                text: i18n("Save and restart service")
                icon.name: "document-save"
                enabled: !lowfe.busy
                onClicked: page.save()
            }
        }

        RowLayout {
            visible: lowfe.output !== ""
            Layout.fillWidth: true
            Kirigami.Heading {
                level: 4
                text: i18n("Output:")
                Layout.fillWidth: true
            }
            QQC2.Button {
                text: i18n("Copy")
                icon.name: "edit-copy"
                onClicked: {
                    outputArea.selectAll();
                    outputArea.copy();
                    outputArea.deselect();
                }
            }
            QQC2.Button {
                text: i18n("Clear")
                icon.name: "edit-clear"
                onClicked: lowfe.output = ""
            }
        }

        QQC2.ScrollView {
            visible: lowfe.output !== ""
            Layout.fillWidth: true
            Layout.preferredHeight: Kirigami.Units.gridUnit * 22
            Layout.bottomMargin: Kirigami.Units.largeSpacing

            QQC2.TextArea {
                id: outputArea
                readOnly: true
                selectByMouse: true
                wrapMode: TextEdit.Wrap
                font: Kirigami.Theme.fixedWidthFont
                text: lowfe.output
            }
        }
    }

    QtDialogs.FolderDialog {
        id: folderDialog
        title: i18n("Choose the folder with your lofi music")
        onAccepted: {
            musicField.text = decodeURIComponent(selectedFolder.toString().replace(/^file:\/\//, ""));
            page.touch();
        }
    }
}