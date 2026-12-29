import QtQuick 2.0
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: sheet
    anchors.fill: parent
    visible: open
    property bool open: false
    property bool busy: false
    property bool daemonOnline: false
    property string errorMessage: ""
    property real u: 1
    property string urlText: "https://github.com/"
    signal closeRequested()
    signal submitRequested(string url)
    onOpenChanged: if (open) errorMessage = ""

    function enterKey(key) {
        errorMessage = ""
        if (key === "Clear") urlText = ""
        else if (key === "⌫") urlText = urlText.slice(0, -1)
        else if (key === "https://") urlText = key
        else if (key === "github.com/" || key === "raw.githubusercontent.com/") urlText = "https://" + key
        else urlText += key
    }

    Rectangle { anchors.fill: parent; color: Theme.colors.bgModalScrim }
    MouseArea { anchors.fill: parent }
    Rectangle {
        anchors.centerIn: parent
        width: Math.min(parent.width - Theme.px(32, sheet.u), Theme.px(1080, sheet.u))
        height: layout.implicitHeight + Theme.px(32, sheet.u)
        radius: Theme.px(14, sheet.u)
        color: Theme.colors.bgSurface
        border.color: Theme.colors.borderStrong

        Column {
            id: layout
            anchors.centerIn: parent
            width: parent.width - Theme.px(32, sheet.u)
            spacing: Theme.px(10, sheet.u)
            Item {
                width: parent.width
                height: Theme.px(54, sheet.u)
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Add Repository Source"
                    color: Theme.colors.textPrimary
                    font.pixelSize: Theme.px(26, sheet.u)
                    font.bold: true
                }
                Rectangle {
                    anchors.right: parent.right
                    width: Theme.px(112, sheet.u)
                    height: parent.height
                    radius: Theme.px(8, sheet.u)
                    color: closeTap.pressed ? Theme.colors.bgSurfacePressed : Theme.colors.bgSurfaceElevated
                    Label {
                        anchors.centerIn: parent
                        text: "Close"
                        color: Theme.colors.textPrimary
                        font.pixelSize: Theme.px(18, sheet.u)
                    }
                    MouseArea {
                        id: closeTap
                        anchors.fill: parent
                        enabled: !sheet.busy
                        onClicked: sheet.closeRequested()
                    }
                }
            }
            Rectangle {
                width: parent.width
                height: Theme.px(58, sheet.u)
                color: Theme.colors.bgBase
                border.color: Theme.colors.accent
                radius: Theme.px(8, sheet.u)
                Text {
                    anchors { left: parent.left; leftMargin: Theme.px(14, sheet.u); verticalCenter: parent.verticalCenter }
                    width: parent.width - Theme.px(28, sheet.u)
                    text: sheet.urlText + "|"
                    textFormat: Text.PlainText
                    elide: Text.ElideLeft
                    color: Theme.colors.textPrimary
                    font.family: "monospace"
                    font.pixelSize: Theme.px(22, sheet.u)
                }
            }
            Repeater {
                model: 5
                Row {
                    id: keyRow
                    property bool shortcuts: index === 0
                    property var keys: [
                        ["github.com/", "https://", "/index.json", ".com", ".io", "raw.githubusercontent.com/"],
                        "1234567890".split(""),
                        "qwertyuiop".split(""),
                        "asdfghjkl-_".split(""),
                        "zxcvbnm./".split("").concat(["⌫", "Clear"])
                    ][index]
                    width: layout.width
                    spacing: Theme.px(6, sheet.u)
                    enabled: !sheet.busy
                    Repeater {
                        model: keyRow.keys
                        Rectangle {
                            property real share: keyRow.shortcuts ? [0.18, 0.13, 0.17, 0.1, 0.08, 0.34][index] : 1 / keyRow.keys.length
                            width: Math.floor((keyRow.width - (keyRow.keys.length - 1) * keyRow.spacing) * share)
                            height: Theme.px(50, sheet.u)
                            radius: Theme.px(7, sheet.u)
                            color: keyTap.pressed ? Theme.colors.accentPressed :
                                   (keyRow.shortcuts ? Theme.colors.accentSoft : Theme.colors.bgSurfaceElevated)
                            Label {
                                anchors.centerIn: parent
                                text: modelData
                                color: Theme.colors.textPrimary
                                font.pixelSize: Theme.px(keyRow.shortcuts ? 16 : (modelData === "Clear" ? 17 : 23), sheet.u)
                            }
                            MouseArea {
                                id: keyTap
                                anchors.fill: parent
                                onClicked: sheet.enterKey(modelData)
                            }
                        }
                    }
                }
            }
            Rectangle {
                visible: sheet.errorMessage !== "" || !sheet.daemonOnline
                width: parent.width
                height: Theme.px(46, sheet.u)
                color: Theme.colors.dangerSoft
                radius: Theme.px(6, sheet.u)
                Label {
                    anchors.centerIn: parent
                    width: parent.width - Theme.px(20, sheet.u)
                    text: sheet.errorMessage || "Daemon offline"
                    textFormat: Text.PlainText
                    color: Theme.colors.danger
                    font.pixelSize: Theme.px(17, sheet.u)
                    elide: Text.ElideRight
                }
            }
            Item {
                width: parent.width
                height: Theme.px(60, sheet.u)
                Label {
                    anchors { left: parent.left; right: actions.left; rightMargin: Theme.px(14, sheet.u); verticalCenter: parent.verticalCenter }
                    text: "GitHub shorthand https://github.com/user/repo auto-expands to main/index.json"
                    wrapMode: Text.Wrap
                    font.pixelSize: Theme.px(16, sheet.u)
                    color: Theme.colors.textSecondary
                }
                Row {
                    id: actions
                    anchors.right: parent.right
                    spacing: Theme.px(10, sheet.u)
                    Repeater {
                        model: ["Cancel", "Add Source"]
                        Rectangle {
                            width: Theme.px(index ? 158 : 116, sheet.u)
                            height: Theme.px(60, sheet.u)
                            radius: Theme.px(8, sheet.u)
                            color: index ? Theme.colors.accent : Theme.colors.bgSurfaceElevated
                            enabled: !sheet.busy && (!index || (sheet.daemonOnline && sheet.urlText.indexOf("https://") === 0 && sheet.urlText.length > 10))
                            opacity: enabled ? (footerTap.pressed ? 0.7 : 1) : 0.45
                            Label {
                                anchors.centerIn: parent
                                text: index && sheet.busy ? "Working..." : modelData
                                color: index ? Theme.colors.bgBase : Theme.colors.textPrimary
                                font.pixelSize: Theme.px(18, sheet.u)
                                font.bold: true
                            }
                            MouseArea {
                                id: footerTap
                                anchors.fill: parent
                                onClicked: {
                                    if (index) sheet.submitRequested(sheet.urlText)
                                    else sheet.closeRequested()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
