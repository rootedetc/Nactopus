// Native NAC-styled boot/background update prompt dialog.
import QtQuick 2.0
import QtQuick 2.0 as Quick
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: dialog
    anchors.fill: parent
    visible: open

    property bool open: false
    property var updatePrompt: null
    property bool busy: false
    property bool daemonOnline: true
    property real u: height > 0 ? height / 631 : 1

    signal updateNowRequested()
    signal skipRequested()

    readonly property var selfUpdateInfo: (updatePrompt && updatePrompt.self_update) ? updatePrompt.self_update : null
    readonly property bool reinstallOnlySelf: !!(selfUpdateInfo && selfUpdateInfo.requires_reinstall === true)
    readonly property bool hasSelfUpdate: !!(selfUpdateInfo && selfUpdateInfo.available && selfUpdateInfo.requires_reinstall !== true)
    readonly property var packageUpdates: (updatePrompt && updatePrompt.package_updates) ? updatePrompt.package_updates : []
    readonly property int totalUpdates: {
        var computed = (hasSelfUpdate ? 1 : 0) + packageUpdates.length
        if (updatePrompt && typeof updatePrompt.total_count === "number" && updatePrompt.total_count > 0) {
            if (reinstallOnlySelf && selfUpdateInfo && selfUpdateInfo.available === true)
                return Math.max(0, updatePrompt.total_count - 1)
            return updatePrompt.total_count
        }
        return computed
    }
    readonly property string selfChangelogText: hasSelfUpdate ? Theme.formatChangelog(selfUpdateInfo.changelog) : ""

    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", "#000000") }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }            // touches do not reach the page below

    NacText {
        id: heading
        x: 40 * u; y: 20 * u
        size: 48 * u; text: "Updates Available"
    }
    NacText {
        id: note
        anchors { left: heading.left; top: heading.bottom }
        size: 28 * u
        color: dialog.daemonOnline ? Theme.ambiance(Style, "color_info", "#A8B5C2") : Theme.ambiance(Style, "color_orange", "#F59E0B")
        text: (dialog.totalUpdates === 1 ? "1 update" : dialog.totalUpdates + " updates") + (dialog.daemonOnline ? "" : "  ·  Offline")
    }
    Quick.Flickable {
        id: updates
        anchors { top: note.bottom; topMargin: 14 * u; left: heading.left; right: parent.right; rightMargin: 120 * u; bottom: actions.top }
        clip: true
        contentHeight: entries.height
        boundsBehavior: Quick.Flickable.StopAtBounds
        Column {
            id: entries
            width: updates.width
            spacing: 12 * u
            NacText {
                visible: dialog.hasSelfUpdate
                width: parent.width; size: 30 * u
                textFormat: Text.PlainText
                maximumLineCount: 1000
                wrapMode: Text.Wrap
                text: visible ? "Nactopus Store  " + dialog.selfUpdateInfo.version + "\n" + dialog.selfChangelogText : ""
            }
            Item { width: 1; height: 8 * u; visible: dialog.hasSelfUpdate }
            Repeater {
                model: dialog.packageUpdates
                Item {
                    width: entries.width; height: 88 * u
                    Rectangle { width: parent.width; height: 1; color: Theme.ambiance(Style, "color_3", "#334155") }
                    NacText {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width; size: 32 * u
                        text: modelData ? (modelData.name || modelData.id) + "    " + modelData.from + " → " + modelData.to : ""
                    }
                }
            }
        }
    }
    NacScroller {
        list: updates
        line: 88 * u
        anchors { top: updates.top; bottom: updates.bottom; right: parent.right }
        width: 110 * u
    }
    Rectangle { width: parent.width; height: 2; anchors.bottom: actions.top; color: Theme.ambiance(Style, "color_1", "#2EA8E6") }
    Row {
        id: actions
        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter }
        height: 84 * u
        spacing: 24 * u
        LabelButton {
            width: 320 * u; height: parent.height; text: "Update Now"
            enabled: dialog.daemonOnline && !dialog.busy
            onClicked: dialog.updateNowRequested()
        }
        LabelButton { width: 320 * u; height: parent.height; text: "Skip for Now"; onClicked: dialog.skipRequested() }
    }
}
