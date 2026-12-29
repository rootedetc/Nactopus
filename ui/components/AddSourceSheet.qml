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

    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", "#000000") }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }            // touches do not reach the page below

    Item {
        id: header
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: Theme.ambiance(Style, "fcb_header_height", Theme.px(88, u))

        BackButton {
            id: arrow
            width: ScreenInfo.dpiPx(80)
            height: parent.height
            onClicked: sheet.closeRequested()
            VerticalSeparator { anchors.right: parent.right; visible: !arrow.pressed }
        }
        Label {
            anchors { left: arrow.right; leftMargin: Theme.ambiance(Style, "global_margin_4", 24); right: noteLabel.left; verticalCenter: parent.verticalCenter }
            color: Theme.ambiance(Style, "global_header_font_color", "#FFFFFF")
            font.capitalization: Theme.ambiance(Style, "global_header_font_capitalize", Font.MixedCase)
            font.family: Theme.ambiance(Style, "global_header_font_family", "Peugeot")
            font.pixelSize: Theme.ambiance(Style, "global_header_font_size", 34 * u)
            font.weight: Font.Light
            textFormat: Text.PlainText
            elide: Text.ElideRight
            maximumLineCount: 1
            text: "Add Source"
        }
        NacText {
            id: noteLabel
            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
            width: parent.width / 2
            color: Theme.ambiance(Style, "color_orange", "#F59E0B")
            text: sheet.errorMessage
        }
        Rectangle {
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: Theme.ambiance(Style, "global_header_bottom_line_height", 2)
            color: Theme.ambiance(Style, "global_header_bottom_line_color", "#2EA8E6")
        }
    }
    Rectangle {
        id: inputBox
        anchors { top: header.bottom; left: parent.left; right: parent.right; margins: 12 * u }
        height: 64 * u
        color: "transparent"
        border.color: Theme.ambiance(Style, "color_3", "#334155")
        NacText {
            anchors { fill: parent; margins: 10 * u }
            verticalAlignment: Text.AlignVCenter
            size: 32 * u
            textFormat: Text.PlainText
            elide: Text.ElideLeft
            text: sheet.urlText
        }
    }
    Column {
        id: keyboard
        anchors { top: inputBox.bottom; bottom: actions.top; left: parent.left; right: parent.right; margins: 10 * u }
        enabled: !sheet.busy
        Repeater {
            model: ["1234567890".split(""), "qwertyuiop".split(""), "asdfghjkl-_".split(""), "zxcvbnm./".split(""), ["https://", "github.com/", "raw.githubusercontent.com/", "/index.json", "⌫"]]
            Row {
                id: keyRow
                property var keys: modelData
                width: keyboard.width
                height: Math.max(Theme.px(50, sheet.u), keyboard.height / 5)
                Repeater {
                    model: keyRow.keys
                    Rectangle {
                        width: keyRow.width / keyRow.keys.length
                        height: keyRow.height
                        color: touch.pressed ? Theme.ambiance(Style, "global_button_background_color_down", "#1E3A5F") : "transparent"
                        NacText {
                            anchors.centerIn: parent
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            size: modelData.length > 10 ? 22 * sheet.u : 30 * sheet.u
                            text: modelData === "raw.githubusercontent.com/" ? "GitHub Raw" : modelData
                        }
                        MouseArea { id: touch; anchors.fill: parent; onClicked: sheet.enterKey(modelData) }
                    }
                }
            }
        }
    }
    Rectangle { width: parent.width; height: 2; anchors.bottom: actions.top; color: Theme.ambiance(Style, "color_1", "#2EA8E6") }
    Row {
        id: actions
        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter }
        height: 84 * u
        LabelButton { width: 220 * u; height: parent.height; text: "Clear"; onClicked: sheet.enterKey("Clear") }
        LabelButton {
            width: 300 * u; height: parent.height
            text: sheet.busy ? "Adding..." : "Add Source"
            enabled: sheet.daemonOnline && !sheet.busy && sheet.urlText !== ""
            onClicked: sheet.submitRequested(sheet.urlText)
        }
    }
}
