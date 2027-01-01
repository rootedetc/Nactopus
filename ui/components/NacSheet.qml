// A page over the page: a title, some lines of text and one to three buttons. For "Keep it?", explanations and answers.
import QtQuick 2.0
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: sheet
    property string title
    property string text
    property string warning                       // in orange, below the text
    property var buttons: []                      // names, from left to right
    property bool busy: false                     // something is being done: no buttons, "One moment"
    readonly property real u: height > 0 ? height / 533 : 1
    signal chosen(int number)
    anchors.fill: parent

    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", "#000000") }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }

    NacText { id: head; x: 40 * u; y: 30 * u; width: parent.width - 80 * u; elide: Text.ElideRight; size: 48 * u; text: sheet.title }
    NacText {
        id: body
        anchors { left: head.left; right: head.right; top: head.bottom; topMargin: 18 * u }
        textFormat: Text.PlainText
        size: 32 * u
        maximumLineCount: 9
        wrapMode: Text.WordWrap
        lineHeight: 1.1
        color: Theme.ambiance(Style, "color_info", "#A8B5C2")
        text: sheet.text
    }
    NacText {
        anchors { left: head.left; right: head.right; top: body.bottom; topMargin: 14 * u }
        textFormat: Text.PlainText
        size: 32 * u
        maximumLineCount: 3
        wrapMode: Text.WordWrap
        color: Theme.ambiance(Style, "color_orange", "#F59E0B")
        text: sheet.busy ? "" : sheet.warning
    }
    Rectangle { x: 40 * u; y: 422 * u; width: parent.width - 80 * u; height: Math.max(1, ScreenInfo.dpiPx(2)); color: Theme.ambiance(Style, "color_1", "#2EA8E6") }
    NacText { x: 40 * u; y: 454 * u; size: 34 * u; color: Theme.ambiance(Style, "color_info", "#A8B5C2"); visible: sheet.busy; text: "One moment" }
    Row {
        x: 24 * u; y: 432 * u
        visible: !sheet.busy
        Repeater {
            model: sheet.buttons.length
            LabelButton {
                width: label.implicitWidth + 60 * u; height: 88 * u
                text: sheet.buttons[index]
                onClicked: sheet.chosen(index)
            }
        }
    }
}
