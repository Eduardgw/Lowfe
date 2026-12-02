import QtQuick
import org.kde.plasma.plasma5support as P5Support

// Bridge between plasmoid and Lowfe CLI
// I'ts the only interface local, that's know where the script is and how call it
// The plasmoid never touches the lock, mdp or the systemd directly

QtObject {
    id: root

    readonly property string cliPath: decodeURIComponent(Qt.resolvedUrl("../../scripts/lowfe").toString().replace(/^file:\/\//, ""))

    property int pollInterval: 0

    property bool busy: false
    property string output: ""

    // Lowfe status
    property bool known: false
    property string unit: "unknown"       // ok | stale | absent | error
    property string service: "unknown"    // active | inactive | failed | activating | unknown
    property string music: "unknown"      // ok | empty | missing
    property string musicDir: ""
    property string version: ""
    property bool radioOn: true
    property string why: ""

    // Music Library index
    readonly property bool indexing: service === "active" && why.indexOf("indexing") === 0
    readonly property int indexedCount: indexing ? (parseInt(why.split(":")[1]) || 0) : 0
    readonly property bool emptyLibrary: service === "active" && why === "empty_library"

    readonly property bool needsSetup: known && (unit !== "ok" || music !== "ok" || service === "failed")

    // Config list
    property var cfg: ({})
    signal configLoaded()

    property var _callbacks: ({})
    property int _pending: 0

    function shq(s) {
        return "'" + String(s).replace(/'/g, "'\\''") + "'";
    }

    function cmd(args) {
        return "sh " + shq(cliPath) + " " + args;
    }

    function parseLines(text) {
        const kv = {};
        String(text || "").split("\n").forEach(line => {
            const i = line.indexOf("=");
            if (i > 0) kv[line.slice(0, i)] = line.slice(i + 1);
        });
        return kv;
    }

    function execute(command, callback) {
        if (_callbacks.hasOwnProperty(command)) return;
        _callbacks[command] = callback || null;
        _pending += 1;
        busy = true;
        runner.connectSource(command);
    }

    function run(args, callback) {
        execute(cmd(args), callback);
    }

    function handleStatus(code, out, err) {
        const kv = parseLines(out);
        if (!kv.unit) {
            unit = "error";
            output = String(err || "").trim();
            known = true;
            return;
        }
        unit = kv.unit;
        service = kv.service || "unknown";
        music = kv.music || "unknown";
        musicDir = kv.music_dir || "";
        version = kv.version || "";
        radioOn = kv.radio !== "off";
        why = kv.why || "";
        known = true;
    }

    function refresh() {
        run("status", handleStatus);
    }

    function loadConfig() {
        run("config list", (code, out) => {
            cfg = parseLines(out);
            configLoaded();
        });
    }

    function saveConfig(values, callback) {
        const parts = Object.keys(values).map(k => cmd("config set " + k + " " + shq(values[k])));
        if (parts.length === 0) {
            if (callback) callback(true);
            return;
        }
        if (unit === "ok" || unit === "stale") parts.push(cmd("restart --no-block"));
        execute(parts.join(" && "), (code, out, err) => {
            output = (String(out) + String(err)).trim();
            refresh();
            if (callback) callback(code === 0);
        });
    }

    function _report(callback) {
        return (code, out, err) => {
            output = (String(out) + String(err)).trim();
            refresh();
            if (callback) callback(code === 0);
        };
    }

    function setup(callback)     { run("setup", _report(callback)); }
    function uninstall(callback) { run("uninstall", _report(callback)); }
    function diagnose(callback)  { run("doctor", _report(callback)); }
    function showLog(callback)   { run("log 60", _report(callback)); }

    property var runner: P5Support.DataSource {
        engine: "executable"
        onNewData: (source, data) => {
            const cb = root._callbacks[source];
            delete root._callbacks[source];
            disconnectSource(source);
            root._pending = Math.max(0, root._pending - 1);
            root.busy = root._pending > 0;
            if (cb) cb(data["exit code"], data["stdout"] || "", data["stderr"] || "");
        }
    }

    property var poller: P5Support.DataSource {
        engine: "executable"
        interval: root.pollInterval
        connectedSources: root.pollInterval > 0 ? [root.cmd("status")] : []
        onNewData: (source, data) => root.handleStatus(data["exit code"], data["stdout"] || "", data["stderr"] || "")
    }
}
