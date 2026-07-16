import QtQuick
import Quickshell
import qs.Common
import qs.Services
import qs.Widgets
import qs.Modules.Plugins

PluginComponent {
    id: root

    property var displaySinks: []
    property var combinedOutputs: []
    property var selectedSinks: ({})

    readonly property int combinedCount: combinedOutputs.length

    property string namePrefix: "multi"

    Component.onCompleted: {
        if (pluginService) {
            namePrefix = pluginService.loadPluginData("multiAudio", "namePrefix", "multi") || "multi"
        }
        refreshState()
    }

    ccWidgetIcon: "speaker_group"
    ccWidgetPrimaryText: "Multi Audio"
    ccWidgetSecondaryText: combinedCount > 0
        ? combinedCount + " active"
        : "Combine outputs"
    ccWidgetIsActive: combinedCount > 0

    onCcWidgetToggled: {}

    Timer {
        id: refreshTimer
        interval: 3000
        running: true
        repeat: true
        onTriggered: refreshState()
    }

    property var _allSinks: []
    property var _allCombined: []
    property int _pendingFetches: 0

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
                    if (/^\d/.test(parts[i]) || parts[i].length <= 2) {
                        parts.splice(i)
                        break
                    }
                }
                const display = parts.join(" ").replace(/_/g, " ")
                return display.length > 36 ? display.substring(0, 33) + "..." : display
            }
            const fallback = vp.replace(/_/g, " ")
            return fallback.length > 36 ? fallback.substring(0, 33) + "..." : fallback
        }
        if (busPart.startsWith("pci-")) return "Built-in Audio"
        const fb = busPart.replace(/_/g, " ")
        return fb.length > 36 ? fb.substring(0, 33) + "..." : fb
    }

    function sinkIconName(name) {
        if (!name) return "speaker"
        const lower = name.toLowerCase()
        if (lower.includes("usb")) return "headset"
        if (lower.includes("hdmi")) return "tv"
        if (lower.includes("bluetooth") || lower.includes("bluez")) return "headset"
        if (lower.includes("pci") || lower.includes("analog")) return "speaker"
        return "speaker"
    }

    function refreshState() {
        _pendingFetches = 2

        Proc.runCommand("multiAudio.listSinks", ["sh", "-c", "pactl list short sinks 2>/dev/null"], (out, code) => {
            const parsed = []
            if (code === 0) {
                const lines = out.trim().split("\n").filter(l => l)
                for (const line of lines) {
                    const parts = line.split("\t")
                    if (parts.length >= 2) {
                        parsed.push({
                            id: parts[0],
                            name: parts[1],
                            display: friendlyName(parts[1]),
                            icon: sinkIconName(parts[1])
                        })
                    }
                }
            }
            _allSinks = parsed
            _pendingFetches--
            if (_pendingFetches <= 0) _updateDisplay()
        }, 100)

        Proc.runCommand("multiAudio.listCombineMods", ["sh", "-c",
            "pactl list modules 2>/dev/null | awk '" +
            "/^Module #/{mod=$2; gsub(/#/,\"\",mod)} " +
            "/Name: module-combine-sink/{comb=1} " +
            "/Argument:/{if(comb==1){args=$0; sub(/^[ \\t]*Argument:[ \\t]*/,\"\",args); " +
            "print mod \"|\" args; comb=0}}'"
        ], (out, code) => {
            const combined = []
            if (code === 0) {
                const lines = out.trim().split("\n").filter(l => l)
                for (const line of lines) {
                    const sep = line.indexOf("|")
                    if (sep < 0) continue
                    const modId = line.substring(0, sep)
                    const args = line.substring(sep + 1)
                    const sn = args.match(/sink_name=(\S+)/)
                    const sl = args.match(/sinks=(\S+)/)
                    const slaves = sl ? sl[1].split(",").filter(s => s) : []
                    combined.push({
                        moduleId: modId,
                        sinkName: sn ? sn[1] : "",
                        slaves: slaves,
                        displaySlaves: slaves.map(s => friendlyName(s))
                    })
                }
            }
            _allCombined = combined
            _pendingFetches--
            if (_pendingFetches <= 0) _updateDisplay()
        }, 100)
    }

    function _updateDisplay() {
        const exclude = {}
        for (const co of _allCombined) {
            if (co.sinkName) exclude[co.sinkName] = true
            for (const s of co.slaves) exclude[s] = true
        }
        const visible = []
        for (const s of _allSinks) {
            if (!exclude[s.name]) visible.push(s)
        }
        displaySinks = visible
        combinedOutputs = _allCombined

        const keep = {}
        for (const name of Object.keys(selectedSinks)) {
            if (!exclude[name] && selectedSinks[name])
                keep[name] = true
        }
        selectedSinks = keep
    }

    function createCombinedSink() {
        const slaves = Object.keys(selectedSinks).filter(k => selectedSinks[k])
        if (slaves.length < 2) {
            ToastService.showError("Multi Audio", "Select at least 2 output devices")
            return
        }
        const idx = combinedOutputs.length + 1
        const prefix = namePrefix.replace(/[^a-zA-Z0-9_-]/g, "_").substring(0, 20) || "multi"
        const sinkName = prefix + "_output_" + idx
        const slaveList = slaves.join(",")
        Quickshell.execDetached(["sh", "-c",
            "pactl load-module module-combine-sink sink_name=" + sinkName + " sinks=" + slaveList +
            " && pactl set-default-sink " + sinkName])
        const shortNames = slaves.map(s => friendlyName(s)).join(" + ")
        ToastService.showInfo("Multi Audio", "Created \"" + sinkName + "\"\n" + shortNames)
        selectedSinks = ({})
        refreshTimer.restart()
    }

    function removeCombinedSink(moduleId, sinkName) {
        Quickshell.execDetached(["pactl", "unload-module", moduleId])
        ToastService.showInfo("Multi Audio", "Removed \"" + (sinkName || "combined") + "\"")
        refreshTimer.restart()
    }

    function toggleSink(name) {
        const copy = Object.assign({}, selectedSinks)
        if (copy[name]) { delete copy[name] } else { copy[name] = true }
        selectedSinks = copy
    }

    readonly property int selectedCount: Object.values(selectedSinks).filter(v => v).length

    ccDetailContent: Component {
        Rectangle {
            id: detailRoot
            implicitHeight: headerRow.height + scrollContent.height + Theme.spacingM
            color: Theme.nestedSurface
            radius: Theme.cornerRadius
            border.color: Theme.outlineMedium
            border.width: Theme.layerOutlineWidth

            Row {
                id: headerRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.leftMargin: Theme.spacingM
                anchors.rightMargin: Theme.spacingM
                anchors.topMargin: Theme.spacingS
                height: 40

                StyledText {
                    id: headerLabel
                    text: "Multi Audio Output"
                    font.pixelSize: Theme.fontSizeLarge
                    color: Theme.surfaceText
                    font.weight: Font.Medium
                    anchors.verticalCenter: parent.verticalCenter
                }

                Item { height: 1; width: parent.width - headerLabel.width - gearBtn.width }

                DankActionButton {
                    id: gearBtn
                    anchors.verticalCenter: parent.verticalCenter
                    iconName: "settings"
                    buttonSize: 28
                    iconSize: 16
                    iconColor: Theme.surfaceVariantText
                    onClicked: {
                        PopoutService.closeControlCenter()
                        PopoutService.openSettingsWithTab("plugins")
                    }
                }
            }

            DankFlickable {
                id: scrollContent
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: headerRow.bottom
                anchors.bottom: parent.bottom
                anchors.margins: Theme.spacingM
                anchors.topMargin: Theme.spacingS
                contentHeight: contentColumn.height
                clip: true

                Column {
                    id: contentColumn
                    width: parent.width
                    spacing: Theme.spacingS

                StyledText {
                    text: "Available Outputs"
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.surfaceVariantText
                    font.weight: Font.Medium
                    height: 28
                    verticalAlignment: Text.AlignVCenter
                    visible: root.displaySinks.length > 0
                }

                Repeater {
                    model: root.displaySinks

                    delegate: Rectangle {
                        id: sinkRow
                        required property var modelData
                        width: parent.width
                        height: 50
                        radius: Theme.cornerRadius
                        color: rowMouse.containsMouse ? Theme.primaryHoverLight : Theme.surfaceLight
                        border.color: root.selectedSinks[modelData.name] ? Theme.primary : Theme.outlineLight
                        border.width: root.selectedSinks[modelData.name] ? 2 : 1

                        DankRipple {
                            id: sinkRipple
                            cornerRadius: sinkRow.radius
                        }

                        MouseArea {
                            id: rowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onPressed: mouse => sinkRipple.trigger(mouse.x, mouse.y)
                            onClicked: root.toggleSink(modelData.name)
                        }

                        Row {
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: Theme.spacingM
                            spacing: Theme.spacingS

                            DankIcon {
                                name: root.selectedSinks[modelData.name] ? "check_box" : "check_box_outline_blank"
                                color: root.selectedSinks[modelData.name] ? Theme.primary : Theme.surfaceText
                                size: Theme.iconSize - 4
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            DankIcon {
                                name: modelData.icon || "speaker"
                                color: root.selectedSinks[modelData.name] ? Theme.primary : Theme.surfaceText
                                size: Theme.iconSize - 4
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            StyledText {
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.display || modelData.name
                                font.pixelSize: Theme.fontSizeMedium
                                color: Theme.surfaceText
                                font.weight: root.selectedSinks[modelData.name] ? Font.Medium : Font.Normal
                                elide: Text.ElideRight
                                width: parent.parent.width - Theme.iconSize * 3 - Theme.spacingS * 3 - Theme.spacingM * 2
                            }
                        }
                    }
                }

                StyledText {
                    text: "No audio devices available"
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.surfaceVariantText
                    visible: root.displaySinks.length === 0
                }

                DankButton {
                    width: parent.width
                    text: "Create Combined Output"
                    enabled: root.selectedCount >= 2
                    visible: root.displaySinks.length > 0
                    onClicked: root.createCombinedSink()
                }

                Item {
                    width: parent.width
                    height: 1
                    visible: root.combinedCount > 0
                }

                StyledText {
                    visible: root.combinedCount > 0
                    text: "Active Combined Outputs"
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.surfaceVariantText
                    font.weight: Font.Medium
                    height: 28
                    verticalAlignment: Text.AlignVCenter
                }

                Repeater {
                    model: root.combinedOutputs

                    delegate: Rectangle {
                        id: combinedRow
                        required property var modelData
                        width: parent.width
                        height: 50
                        radius: Theme.cornerRadius
                        color: combinedMouse.containsMouse ? Theme.primaryHoverLight : Theme.surfaceLight
                        border.color: Theme.outlineLight
                        border.width: 1

                        DankRipple {
                            id: combinedRipple
                            cornerRadius: combinedRow.radius
                        }

                        MouseArea {
                            id: combinedMouse
                            anchors.fill: parent
                            anchors.rightMargin: 44
                            hoverEnabled: true
                        }

                        Row {
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: Theme.spacingM
                            spacing: Theme.spacingS

                            DankIcon {
                                name: "speaker_group"
                                color: Theme.primary
                                size: Theme.iconSize - 4
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.parent.width - Theme.iconSize - Theme.spacingS * 2 - 80 - Theme.spacingM * 2

                                StyledText {
                                    text: modelData.sinkName || "combined"
                                    font.pixelSize: Theme.fontSizeMedium
                                    color: Theme.surfaceText
                                    font.weight: Font.Medium
                                    elide: Text.ElideRight
                                    width: parent.width
                                }

                                StyledText {
                                    text: modelData.displaySlaves.length > 0
                                        ? modelData.displaySlaves.join("  +  ")
                                        : "No devices"
                                    font.pixelSize: Theme.fontSizeSmall * 0.85
                                    color: Theme.surfaceVariantText
                                    elide: Text.ElideRight
                                    width: parent.width
                                }
                            }
                        }

                        DankActionButton {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.right: parent.right
                            anchors.rightMargin: Theme.spacingM
                            iconName: "delete"
                            buttonSize: 28
                            iconSize: 16
                            iconColor: Theme.error
                            onClicked: root.removeCombinedSink(modelData.moduleId, modelData.sinkName)
                        }
                    }
                }

                Item { width: 1; height: Theme.spacingXS }
                }
            }
        }
    }

    horizontalBarPill: Component {
        Row {
            spacing: Theme.spacingXS

            DankIcon {
                name: root.combinedCount > 0 ? "speaker_group" : "speaker"
                color: root.combinedCount > 0 ? Theme.primary : Theme.surfaceVariantText
                size: Theme.iconSize - 4
                anchors.verticalCenter: parent.verticalCenter
            }

            StyledText {
                text: root.combinedCount > 0 ? String(root.combinedCount) : ""
                color: root.combinedCount > 0 ? Theme.primary : Theme.surfaceVariantText
                font.pixelSize: Theme.fontSizeMedium
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }
}
