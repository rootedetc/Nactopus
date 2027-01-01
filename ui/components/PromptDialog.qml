// Native NAC-styled interactive prompt dialog (confirm, choose, notice).
import QtQuick 2.0
import QtQuick 2.0 as Quick
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: promptDialog
    anchors.fill: parent
    visible: false

    property var promptData: null
    property bool busy: false
    property real u: height > 0 ? height / 631 : 1

    signal answered(string promptId, string value)
    signal dismissed(string promptId)

    function trimmed(value) {
        if (value === null || value === undefined) return ""
        return String(value).replace(/^\s+|\s+$/g, "")
    }

    function normalizedType(data) {
        var raw = data ? trimmed(data.type).toLowerCase() : ""
        if (raw === "confirm" || raw === "choose" || raw === "notice") return raw
        return "notice"
    }

    function normalizedOptions(data) {
        var raw = (data && data.options && data.options.length !== undefined && typeof data.options !== "string")
            ? data.options : []
        var out = []
        for (var i = 0; i < raw.length; i++) {
            var item = raw[i]
            if (item === null || item === undefined) continue
            out.push(item)
        }
        return out
    }

    function optionLabel(opt) {
        if (opt && typeof opt === "object") {
            if (opt.label !== undefined && opt.label !== null && trimmed(opt.label) !== "") return String(opt.label)
            if (opt.text !== undefined && opt.text !== null && trimmed(opt.text) !== "") return String(opt.text)
            if (opt.value !== undefined && opt.value !== null) return String(opt.value)
            return ""
        }
        return opt === null || opt === undefined ? "" : String(opt)
    }

    function optionValue(opt) {
        if (opt && typeof opt === "object") {
            if (opt.value !== undefined && opt.value !== null) return String(opt.value)
            return optionLabel(opt)
        }
        return opt === null || opt === undefined ? "" : String(opt)
    }

    function emitAnswer(value) {
        if (promptDialog.busy) return
        var pid = promptDialog.promptId
        if (pid === "") return
        promptDialog.answered(pid, value === null || value === undefined ? "" : String(value))
    }

    function emitDismiss() {
        var pid = promptDialog.promptId
        if (pid === "") return
        promptDialog.dismissed(pid)
    }

    readonly property string promptId: (promptData && typeof promptData.id === "string") ? trimmed(promptData.id) : ""
    readonly property string promptType: normalizedType(promptData)
    readonly property string titleText: {
        var t = promptData ? trimmed(promptData.title) : ""
        if (t !== "") return t
        if (promptType === "confirm") return "Confirm"
        if (promptType === "choose") return "Choose an Option"
        return "Notice"
    }
    readonly property string messageText: (promptData && promptData.message !== undefined && promptData.message !== null)
        ? String(promptData.message) : ""
    readonly property string yesText: {
        var v = promptData ? trimmed(promptData.yesLabel !== undefined ? promptData.yesLabel : promptData.yes_label) : ""
        return v !== "" ? v : "Yes"
    }
    readonly property string noText: {
        var v = promptData ? trimmed(promptData.noLabel !== undefined ? promptData.noLabel : promptData.no_label) : ""
        return v !== "" ? v : "No"
    }
    readonly property string okText: {
        var v = promptData ? trimmed(promptData.okLabel !== undefined ? promptData.okLabel : promptData.ok_label) : ""
        return v !== "" ? v : "OK"
    }
    readonly property var optionsList: normalizedOptions(promptData)

    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", "#000000") }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }            // touches do not reach the page below

    Item {
        id: header
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: Theme.ambiance(Style, "fcb_header_height", Theme.px(88, promptDialog.u))
        BackButton {
            id: arrow
            width: ScreenInfo.dpiPx(80)
            height: parent.height
            onClicked: promptDialog.emitDismiss()
            VerticalSeparator { anchors.right: parent.right; visible: !arrow.pressed }
        }
        Label {
            anchors { left: arrow.right; leftMargin: Theme.ambiance(Style, "global_margin_4", 24); right: parent.right; verticalCenter: parent.verticalCenter }
            color: Theme.ambiance(Style, "global_header_font_color", "#FFFFFF")
            font.capitalization: Theme.ambiance(Style, "global_header_font_capitalize", Font.MixedCase)
            font.family: Theme.ambiance(Style, "global_header_font_family", "Peugeot")
            font.pixelSize: Theme.ambiance(Style, "global_header_font_size", 34 * promptDialog.u)
            font.weight: Font.Light
            textFormat: Text.PlainText
            elide: Text.ElideRight
            maximumLineCount: 1
            text: promptDialog.titleText
        }
        Rectangle {
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: Theme.ambiance(Style, "global_header_bottom_line_height", 2)
            color: Theme.ambiance(Style, "global_header_bottom_line_color", "#2EA8E6")
        }
    }

    Quick.Flickable {
        id: bodyScroll
        anchors {
            top: header.bottom
            topMargin: 16 * promptDialog.u
            bottom: actions.top
            left: parent.left
            right: parent.right
            leftMargin: 32 * promptDialog.u
            rightMargin: scroller.needed ? 120 * promptDialog.u : 32 * promptDialog.u
        }
        clip: true
        contentHeight: bodyColumn.height + 24 * promptDialog.u
        boundsBehavior: Quick.Flickable.StopAtBounds

        Column {
            id: bodyColumn
            width: bodyScroll.width
            spacing: 16 * promptDialog.u

            NacText {
                width: parent.width
                visible: text !== ""
                size: 30 * promptDialog.u
                wrapMode: Text.Wrap
                maximumLineCount: 1000
                text: promptDialog.messageText
            }

            Column {
                width: parent.width
                visible: promptDialog.promptType === "choose"
                spacing: 12 * promptDialog.u

                NacText {
                    width: parent.width
                    visible: promptDialog.optionsList.length === 0
                    size: 26 * promptDialog.u
                    color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                    text: "No options available."
                }

                Repeater {
                    model: promptDialog.promptType === "choose" ? promptDialog.optionsList : []
                    Rectangle {
                        id: optionRow
                        width: bodyColumn.width
                        height: 88 * promptDialog.u
                        color: optionTouch.pressed
                            ? Theme.ambiance(Style, "global_button_background_color_down", "#1E3A5F")
                            : Theme.ambiance(Style, "global_content_background_color", "#000000")
                        border.width: 2
                        border.color: optionTouch.pressed
                            ? Theme.ambiance(Style, "color_1", "#2EA8E6")
                            : Theme.ambiance(Style, "color_3", "#334155")

                        NacText {
                            anchors {
                                left: parent.left
                                leftMargin: 24 * promptDialog.u
                                right: parent.right
                                rightMargin: 24 * promptDialog.u
                                verticalCenter: parent.verticalCenter
                            }
                            size: 30 * promptDialog.u
                            text: promptDialog.optionLabel(modelData)
                        }

                        MouseArea {
                            id: optionTouch
                            anchors.fill: parent
                            enabled: !promptDialog.busy
                            onClicked: promptDialog.emitAnswer(promptDialog.optionValue(modelData))
                        }
                    }
                }
            }
        }
    }

    NacScroller {
        id: scroller
        visible: scroller.needed
        list: bodyScroll
        line: 88 * promptDialog.u
        anchors { top: bodyScroll.top; bottom: bodyScroll.bottom; right: parent.right }
        width: 110 * promptDialog.u
    }

    Rectangle {
        width: parent.width
        height: 2
        anchors.bottom: actions.top
        color: Theme.ambiance(Style, "color_1", "#2EA8E6")
    }

    Row {
        id: actions
        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter }
        height: 84 * promptDialog.u
        spacing: 24 * promptDialog.u

        LabelButton {
            visible: promptDialog.promptType === "confirm"
            width: 260 * promptDialog.u; height: parent.height
            text: promptDialog.yesText
            enabled: !promptDialog.busy
            onClicked: promptDialog.emitAnswer("yes")
        }
        LabelButton {
            visible: promptDialog.promptType === "confirm"
            width: 260 * promptDialog.u; height: parent.height
            text: promptDialog.noText
            enabled: !promptDialog.busy
            onClicked: promptDialog.emitAnswer("no")
        }
        LabelButton {
            visible: promptDialog.promptType === "notice"
            width: 280 * promptDialog.u; height: parent.height
            text: promptDialog.okText
            enabled: !promptDialog.busy
            onClicked: promptDialog.emitAnswer("ok")
        }
        LabelButton {
            width: promptDialog.promptType === "choose" ? 260 * promptDialog.u : 220 * promptDialog.u
            height: parent.height
            text: promptDialog.promptType === "notice" ? "Close" : "Cancel"
            onClicked: promptDialog.emitDismiss()
        }
    }
}
