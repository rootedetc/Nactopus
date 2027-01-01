// Explicit confirmation sheet for settings resets and other additional changes.
import QtQuick 2.0
import QtQuick 2.0 as Quick
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: confirmSheet
    anchors.fill: parent
    visible: open

    property bool open: false
    property string title: "Confirm Changes"
    property string message: ""
    property string details: ""
    property string confirmLabel: "Confirm"
    property bool busy: false
    property bool daemonOnline: true
    property real u: height > 0 ? height / 631 : 1

    signal confirmed()
    signal cancelled()

    readonly property bool canConfirm: daemonOnline && !busy

    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", "#000000") }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }

    Item {
        id: header
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: Theme.ambiance(Style, "fcb_header_height", Theme.px(88, confirmSheet.u))
        BackButton {
            id: arrow
            width: ScreenInfo.dpiPx(80)
            height: parent.height
            onClicked: confirmSheet.cancelled()
            VerticalSeparator { anchors.right: parent.right; visible: !arrow.pressed }
        }
        Label {
            anchors { left: arrow.right; leftMargin: Theme.ambiance(Style, "global_margin_4", 24); right: parent.right; verticalCenter: parent.verticalCenter }
            color: Theme.ambiance(Style, "global_header_font_color", "#FFFFFF")
            font.capitalization: Theme.ambiance(Style, "global_header_font_capitalize", Font.MixedCase)
            font.family: Theme.ambiance(Style, "global_header_font_family", "Peugeot")
            font.pixelSize: Theme.ambiance(Style, "global_header_font_size", 34 * confirmSheet.u)
            font.weight: Font.Light
            textFormat: Text.PlainText
            elide: Text.ElideRight
            maximumLineCount: 1
            text: confirmSheet.title
        }
        Rectangle {
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: Theme.ambiance(Style, "global_header_bottom_line_height", 2)
            color: Theme.ambiance(Style, "global_header_bottom_line_color", "#2EA8E6")
        }
    }
    Quick.Flickable {
        id: bodyScroll
        anchors { top: header.bottom; topMargin: 16 * confirmSheet.u; bottom: actions.top; left: parent.left; right: parent.right; leftMargin: 32 * confirmSheet.u; rightMargin: 120 * confirmSheet.u }
        clip: true
        contentHeight: body.height + 24 * confirmSheet.u
        boundsBehavior: Quick.Flickable.StopAtBounds
        Column {
            id: body
            width: bodyScroll.width
            spacing: 14 * confirmSheet.u
            NacText {
                width: parent.width
                size: 30 * confirmSheet.u
                wrapMode: Text.Wrap
                maximumLineCount: 1000
                text: confirmSheet.message
            }
            NacText {
                width: parent.width
                size: 26 * confirmSheet.u
                color: Theme.ambiance(Style, "color_orange", "#F59E0B")
                visible: text !== ""
                wrapMode: Text.Wrap
                maximumLineCount: 1000
                text: confirmSheet.details
            }
        }
    }
    NacScroller {
        list: bodyScroll
        line: 96 * confirmSheet.u
        anchors { top: bodyScroll.top; bottom: bodyScroll.bottom; right: parent.right }
        width: 110 * confirmSheet.u
    }
    Rectangle { width: parent.width; height: 2; anchors.bottom: actions.top; color: Theme.ambiance(Style, "color_1", "#2EA8E6") }
    Row {
        id: actions
        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter }
        height: 84 * confirmSheet.u
        spacing: 24 * confirmSheet.u
        LabelButton {
            width: 280 * confirmSheet.u; height: parent.height
            text: confirmSheet.busy ? "Applying..." : confirmSheet.confirmLabel
            enabled: confirmSheet.canConfirm
            onClicked: confirmSheet.confirmed()
        }
        LabelButton {
            width: 220 * confirmSheet.u; height: parent.height
            text: "Cancel"
            enabled: !confirmSheet.busy
            onClicked: confirmSheet.cancelled()
        }
    }
}
