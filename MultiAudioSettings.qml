import QtQuick
import Quickshell
import qs.Common
import qs.Services
import qs.Widgets
import qs.Modules.Plugins

PluginSettings {
    id: root
    pluginId: "multiAudio"

    property var displaySinks: []
    property var combinedOutputs: []
    property var selectedSinks: ({})
    readonly property int combinedCount: combinedOutputs.length
    readonly property int selectedCount: Object.values(selectedSinks).filter(v => v).length
    property string namePrefix: "multi"
    property var _allSinks: []
    property var _allCombined: []
    property int _pendingFetches: 0

    function init() {
        namePrefix = pluginService ? (pluginService.loadPluginData("multiAudio", "namePrefix", "multi") || "multi") : "multi"
        refreshState()
    }

    Component.onCompleted: init()

    Connections {
        target: pluginService
        enabled: pluginService !== null
        function onPluginServiceChanged() { if (pluginService) init() }
    }

    Timer {
        id: pollTimer
        interval: 5000
        running: true
        repeat: true
        onTriggered: refreshState()
    }

    function friendlyName(name) {
        if (!name) return ""
        if (!name.startsWith("alsa_output.")) return name.length > 36 ? name.substring(0, 33) + "..." : name
        const inner = name.substring("alsa_output.".length)
        const busPart = inner.split(".")[0] || inner
        if (busPart.startsWith("usb-")) {
            const vp = busPart.substring(4)
            const parts = vp.split("-")
            if (parts.length >= 2) {
                for (let i = 1; i < parts.length; i++) {
                    if (/^\d/.test(parts[i]) || parts[i].length <= 2) { parts.splice(i); break }
                }
                const d = parts.join(" ").replace(/_/g, " ")
                return d.length > 36 ? d.substring(0, 33) + "..." : d
            }
            const f = vp.replace(/_/g, " ")
            return f.length > 36 ? f.substring(0, 33) + "..." : f
        }
        if (busPart.startsWith("pci-")) return "Built-in Audio"
        const fb = busPart.replace(/_/g, " ")
        return fb.length > 36 ? fb.substring(0, 33) + "..." : fb
    }

    function sinkIconName(name) {
        if (!name) return "speaker"
        const l = name.toLowerCase()
        if (l.includes("usb")) return "headset"
        if (l.includes("hdmi")) return "tv"
        if (l.includes("bluetooth") || l.includes("bluez")) return "headset"
        return "speaker"
    }

    function refreshState() {
        _pendingFetches = 2
        Proc.runCommand("multiAudioSettings.listSinks", ["sh", "-c", "pactl list short sinks 2>/dev/null"], (out, code) => {
            const parsed = []
            if (code === 0) {
                for (const line of out.trim().split("\n").filter(l => l)) {
                    const p = line.split("\t")
                    if (p.length >= 2) parsed.push({id: p[0], name: p[1], display: friendlyName(p[1]), icon: sinkIconName(p[1])})
                }
            }
            _allSinks = parsed
            _pendingFetches--
            if (_pendingFetches <= 0) _update()
        }, 100)
        Proc.runCommand("multiAudioSettings.listCombine", ["sh", "-c",
            "pactl list modules 2>/dev/null | awk '/^Module #/{mod=$2;gsub(/#/,\"\",mod)}" +
            "/Name: module-combine-sink/{c=1}" +
            "/Argument:/{if(c==1){a=$0;sub(/^[ \\t]*Argument:[ \\t]*/,\"\",a);print mod\"|\"a;c=0}}'"
        ], (out, code) => {
            const combined = []
            if (code === 0) {
                for (const line of out.trim().split("\n").filter(l => l)) {
                    const s = line.indexOf("|"); if (s < 0) continue
                    const sn = line.substring(s + 1).match(/sink_name=(\S+)/)
                    const sl = line.substring(s + 1).match(/sinks=(\S+)/)
                    const slaves = sl ? sl[1].split(",").filter(x => x) : []
                    combined.push({moduleId: line.substring(0, s), sinkName: sn ? sn[1] : "", slaves: slaves, displaySlaves: slaves.map(x => friendlyName(x))})
                }
            }
            _allCombined = combined
            _pendingFetches--
            if (_pendingFetches <= 0) _update()
        }, 100)
    }

    function _update() {
        const ex = {}
        for (const co of _allCombined) { if (co.sinkName) ex[co.sinkName] = true; for (const s of co.slaves) ex[s] = true }
        const v = []; for (const s of _allSinks) { if (!ex[s.name]) v.push(s) }
        displaySinks = v; combinedOutputs = _allCombined
        const k = {}; for (const n of Object.keys(selectedSinks)) { if (!ex[n] && selectedSinks[n]) k[n] = true }
        selectedSinks = k
    }

    function toggle(name) {
        const c = Object.assign({}, selectedSinks)
        if (c[name]) delete c[name]; else c[name] = true
        selectedSinks = c
    }

    function createCombined() {
        const slaves = Object.keys(selectedSinks).filter(k => selectedSinks[k])
        if (slaves.length < 2) { ToastService.showError("Multi Audio", "Select at least 2 devices"); return }
        const idx = combinedOutputs.length + 1
        const pf = (namePrefix || "multi").replace(/[^a-zA-Z0-9_-]/g, "_").substring(0, 20)
        const snk = pf + "_output_" + idx
        Quickshell.execDetached(["sh", "-c", "pactl load-module module-combine-sink sink_name=" + snk + " sinks=" + slaves.join(",") + " && pactl set-default-sink " + snk])
        ToastService.showInfo("Multi Audio", "Created \"" + snk + "\"\n" + slaves.map(s => friendlyName(s)).join(" + "))
        selectedSinks = ({}); refreshState()
    }

    function removeCombined(moduleId, snk) {
        Quickshell.execDetached(["pactl", "unload-module", moduleId])
        ToastService.showInfo("Multi Audio", "Removed \"" + (snk || "combined") + "\"")
        refreshState()
    }

    Column {
        width: parent.width
        spacing: Theme.spacingM

        StringSetting {
            settingKey: "namePrefix"
            label: "Output Name Prefix"
            description: "Prefix for new combined outputs"
            placeholder: "multi"
            defaultValue: "multi"
        }

        StyledText {
            text: "Available Outputs"
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceVariantText
            font.weight: Font.Medium
        }

        Repeater {
            model: root.displaySinks
            delegate: Rectangle {
                required property var modelData
                width: parent.width; height: 44; radius: Theme.cornerRadius
                color: sm.containsMouse ? Theme.surfaceContainerHighest : Theme.surfaceContainerHigh
                border.color: root.selectedSinks[modelData.name] ? Theme.primary : Theme.outlineLight
                border.width: root.selectedSinks[modelData.name] ? 2 : 1
                DankRipple { cornerRadius: parent.radius }
                MouseArea {
                    id: sm; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onPressed: mouse => parent.DankRipple.trigger(mouse.x, mouse.y)
                    onClicked: root.toggle(modelData.name)
                }
                Row {
                    anchors { left: parent.left; verticalCenter: parent.verticalCenter; leftMargin: Theme.spacingM }
                    spacing: Theme.spacingS
                    DankIcon { name: root.selectedSinks[modelData.name] ? "check_box" : "check_box_outline_blank"; color: root.selectedSinks[modelData.name] ? Theme.primary : Theme.surfaceText; size: Theme.iconSize - 2; anchors.verticalCenter: parent.verticalCenter }
                    DankIcon { name: modelData.icon || "speaker"; color: root.selectedSinks[modelData.name] ? Theme.primary : Theme.surfaceText; size: Theme.iconSize - 2; anchors.verticalCenter: parent.verticalCenter }
                    StyledText { text: modelData.display || modelData.name; font.pixelSize: Theme.fontSizeMedium; color: Theme.surfaceText; font.weight: root.selectedSinks[modelData.name] ? Font.Medium : Font.Normal; elide: Text.ElideRight; width: parent.parent.width - Theme.spacingM - Theme.iconSize * 3 - Theme.spacingS * 2; anchors.verticalCenter: parent.verticalCenter }
                }
            }
        }

        StyledText { text: "No audio devices available"; font.pixelSize: Theme.fontSizeSmall; color: Theme.surfaceVariantText; visible: root.displaySinks.length === 0 }

        DankButton { width: parent.width; text: "Create Combined Output"; enabled: root.selectedCount >= 2; visible: root.displaySinks.length > 0; onClicked: root.createCombined() }

        Rectangle { width: parent.width; height: 1; color: Theme.outline; opacity: 0.3; visible: root.combinedCount > 0 }

        StyledText { visible: root.combinedCount > 0; text: "Active Combined Outputs"; font.pixelSize: Theme.fontSizeSmall; color: Theme.surfaceVariantText; font.weight: Font.Medium }

        Repeater {
            model: root.combinedOutputs
            delegate: Rectangle {
                required property var modelData
                width: parent.width; height: 44; radius: Theme.cornerRadius
                color: Theme.surfaceContainerHigh; border.color: Theme.outlineLight; border.width: 1
                Row {
                    anchors { left: parent.left; verticalCenter: parent.verticalCenter; leftMargin: Theme.spacingM }
                    spacing: Theme.spacingS
                    DankIcon { name: "speaker_group"; color: Theme.primary; size: Theme.iconSize - 2; anchors.verticalCenter: parent.verticalCenter }
                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.parent.width - Theme.iconSize - Theme.spacingS * 2 - 44 - Theme.spacingM * 2
                        StyledText { text: modelData.sinkName || "combined"; font.pixelSize: Theme.fontSizeMedium; color: Theme.surfaceText; font.weight: Font.Medium; elide: Text.ElideRight; width: parent.width }
                        StyledText { text: modelData.displaySlaves.length > 0 ? modelData.displaySlaves.join("  +  ") : "No devices"; font.pixelSize: Theme.fontSizeSmall; color: Theme.surfaceVariantText; elide: Text.ElideRight; width: parent.width }
                    }
                }
                DankActionButton { anchors { verticalCenter: parent.verticalCenter; right: parent.right; rightMargin: Theme.spacingM }; iconName: "delete"; buttonSize: 28; iconSize: 16; iconColor: Theme.error; onClicked: root.removeCombined(modelData.moduleId, modelData.sinkName) }
            }
        }
    }
}
