// Full reinstall instructions for page-changing manager releases.
import QtQuick 2.0
import QtQuick 2.0 as Quick
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: reinstallSheet
    anchors.fill: parent
    visible: open

    property bool open: false
    property string version: ""
    property string instructions: ""
    property string errorText: ""
    property real u: height > 0 ? height / 631 : 1

    signal closeRequested()

    readonly property string bodyText: {
        var text = String(instructions || "").replace(/^\s+|\s+$/g, "")
        if (text === "") text = String(errorText || "").replace(/^\s+|\s+$/g, "")
        if (text === "") text = "The release did not provide reinstall instructions. Use the full setup from the release page; self-update is disabled for this release."
        return text
    }

    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", "#000000") }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }

    Item {
        id: header
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: Theme.ambiance(Style, "fcb_header_height", Theme.px(88, reinstallSheet.u))
        BackButton {
            id: arrow
            width: ScreenInfo.dpiPx(80)
            height: parent.height
            onClicked: reinstallSheet.closeRequested()
            VerticalSeparator { anchors.right: parent.right; visible: !arrow.pressed }
        }
        Label {
            anchors { left: arrow.right; leftMargin: Theme.ambiance(Style, "global_margin_4", 24); right: parent.right; verticalCenter: parent.verticalCenter }
            color: Theme.ambiance(Style, "global_header_font_color", "#FFFFFF")
            font.capitalization: Theme.ambiance(Style, "global_header_font_capitalize", Font.MixedCase)
            font.family: Theme.ambiance(Style, "global_header_font_family", "Peugeot")
            font.pixelSize: Theme.ambiance(Style, "global_header_font_size", 34 * reinstallSheet.u)
            font.weight: Font.Light
            textFormat: Text.PlainText
            elide: Text.ElideRight
            maximumLineCount: 1
            text: "Reinstall Required"
        }
        Rectangle {
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: Theme.ambiance(Style, "global_header_bottom_line_height", 2)
            color: Theme.ambiance(Style, "global_header_bottom_line_color", "#2EA8E6")
        }
    }
    Quick.Flickable {
        id: bodyScroll
        anchors { top: header.bottom; topMargin: 16 * reinstallSheet.u; bottom: actions.top; left: parent.left; right: parent.right; leftMargin: 32 * reinstallSheet.u; rightMargin: 120 * reinstallSheet.u }
        clip: true
        contentHeight: body.height + 24 * reinstallSheet.u
        boundsBehavior: Quick.Flickable.StopAtBounds
        Column {
            id: body
            width: bodyScroll.width
            spacing: 14 * reinstallSheet.u
            NacText {
                width: parent.width
                size: 30 * reinstallSheet.u
                color: Theme.ambiance(Style, "color_orange", "#F59E0B")
                text: reinstallSheet.version ? ("Nactopus " + reinstallSheet.version + " cannot self-update.") : "This release cannot self-update."
            }
            NacText {
                width: parent.width
                size: 28 * reinstallSheet.u
                wrapMode: Text.Wrap
                maximumLineCount: 1000
                text: "Back up packages, settings, sources and state off-device, uninstall Nactopus, reboot, then run the full setup from the new release. Packages, sources and settings are not changed by the refusal."
            }
            NacText {
                width: parent.width
                size: 30 * reinstallSheet.u
                wrapMode: Text.Wrap
                maximumLineCount: 1000
                text: reinstallSheet.bodyText
            }
        }
    }
    NacScroller {
        list: bodyScroll
        line: 96 * reinstallSheet.u
        anchors { top: bodyScroll.top; bottom: bodyScroll.bottom; right: parent.right }
        width: 110 * reinstallSheet.u
    }
    Rectangle { width: parent.width; height: 2; anchors.bottom: actions.top; color: Theme.ambiance(Style, "color_1", "#2EA8E6") }
    Row {
        id: actions
        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter }
        height: 84 * reinstallSheet.u
        LabelButton {
            width: 220 * reinstallSheet.u; height: parent.height
            text: "Close"
            onClicked: reinstallSheet.closeRequested()
        }
    }
}
