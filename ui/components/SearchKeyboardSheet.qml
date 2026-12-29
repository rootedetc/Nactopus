import QtQuick 2.0
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: sheet
    anchors.fill: parent
    visible: open

    property bool open: false
    property string queryText: ""
    property real u: 1

    signal closeRequested()
    signal querySubmitted(string query)

    function enterKey(key) {
        if (key === "Clear") queryText = ""
        else if (key === "\u232b") queryText = queryText.slice(0, -1)
        else if (key === "Space") queryText += " "
        else queryText += key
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
            text: "Search"
        }
        Item { id: noteLabel; anchors.right: parent.right }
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
            text: sheet.queryText
        }
    }
    Column {
        id: keyboard
        anchors { top: inputBox.bottom; bottom: actions.top; left: parent.left; right: parent.right; margins: 10 * u }
        enabled: true
        Repeater {
            model: ["1234567890".split(""), "qwertyuiop".split(""), "asdfghjkl-_".split(""), "zxcvbnm./".split(""), ["Space", "⌫"]]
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
                        NacText { anchors.centerIn: parent; size: 30 * sheet.u; text: modelData }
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
            text: "Search"
            onClicked: sheet.querySubmitted(sheet.queryText)
        }
    }
}
