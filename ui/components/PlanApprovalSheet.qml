// Ordered change plan and explicit approval sheet for graph operations.
import QtQuick 2.0
import QtQuick 2.0 as Quick
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: planSheet
    anchors.fill: parent
    visible: open

    property bool open: false
    property var plan: null
    property bool busy: false
    property bool daemonOnline: true
    property real u: height > 0 ? height / 631 : 1

    signal approveRequested()
    signal cancelRequested()
    signal reviewAgainRequested()

    readonly property var steps: (plan && plan.steps && plan.steps.length !== undefined) ? plan.steps : []
    readonly property var warnings: (plan && plan.warnings && plan.warnings.length !== undefined) ? plan.warnings : []
    readonly property bool blocked: !!(plan && plan.blocked === true)
    readonly property bool stale: !!(plan && (plan.stale === true || plan.errorCode === "stale_plan"))
    readonly property bool canApprove: !!plan && !blocked && !stale && !!plan.token &&
        plan.token !== "" && daemonOnline && !busy
    readonly property string headingText: titleFor(plan ? plan.operation : "")

    function titleFor(operation) {
        if (operation === "install") return "Install Plan"
        if (operation === "update") return "Update Plan"
        if (operation === "update_all") return "Update All Plan"
        if (operation === "enable") return "Enable Plan"
        if (operation === "disable") return "Disable Plan"
        if (operation === "uninstall") return "Removal Plan"
        return "Review Changes"
    }

    function stepLine(step, index) {
        if (!step || typeof step !== "object") return ""
        var action = String(step.action || "")
        var pkg = String(step.pkg || step.id || "")
        var sid = step.source_id ? " [" + String(step.source_id) + "]" : ""
        var from = (step.from_version === null || step.from_version === undefined) ? "" : String(step.from_version)
        var to = (step.to_version === null || step.to_version === undefined) ? "" : String(step.to_version)
        var change = ""
        if (from !== "" && to !== "") change = "  " + from + " -> " + to
        else if (to !== "") change = "  -> " + to
        else if (from !== "") change = "  " + from + " ->"
        var reason = step.reason ? "  — " + String(step.reason) : ""
        return String((index || 0) + 1) + ". " + action + " " + pkg + sid + change + reason
    }

    function warningLine() {
        if (!warnings || warnings.length === 0) return ""
        var lines = []
        for (var i = 0; i < warnings.length; i++) {
            var w = warnings[i]
            if (w === null || w === undefined) continue
            var text = String(w).replace(/^\s+|\s+$/g, "")
            if (text !== "") lines.push("- " + text)
        }
        return lines.join("\n")
    }

    function detailLine() {
        if (plan && plan.detailsText) return String(plan.detailsText)
        return ""
    }

    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", "#000000") }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }

    Item {
        id: header
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: Theme.ambiance(Style, "fcb_header_height", Theme.px(88, planSheet.u))
        BackButton {
            id: arrow
            width: ScreenInfo.dpiPx(80)
            height: parent.height
            onClicked: planSheet.cancelRequested()
            VerticalSeparator { anchors.right: parent.right; visible: !arrow.pressed }
        }
        Label {
            anchors { left: arrow.right; leftMargin: Theme.ambiance(Style, "global_margin_4", 24); right: parent.right; verticalCenter: parent.verticalCenter }
            color: Theme.ambiance(Style, "global_header_font_color", "#FFFFFF")
            font.capitalization: Theme.ambiance(Style, "global_header_font_capitalize", Font.MixedCase)
            font.family: Theme.ambiance(Style, "global_header_font_family", "Peugeot")
            font.pixelSize: Theme.ambiance(Style, "global_header_font_size", 34 * planSheet.u)
            font.weight: Font.Light
            textFormat: Text.PlainText
            elide: Text.ElideRight
            maximumLineCount: 1
            text: planSheet.headingText
        }
        Rectangle {
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: Theme.ambiance(Style, "global_header_bottom_line_height", 2)
            color: Theme.ambiance(Style, "global_header_bottom_line_color", "#2EA8E6")
        }
    }
    Quick.Flickable {
        id: bodyScroll
        anchors { top: header.bottom; topMargin: 16 * planSheet.u; bottom: actions.top; left: parent.left; right: parent.right; leftMargin: 32 * planSheet.u; rightMargin: 120 * planSheet.u }
        clip: true
        contentHeight: body.height + 24 * planSheet.u
        boundsBehavior: Quick.Flickable.StopAtBounds
        Column {
            id: body
            width: bodyScroll.width
            spacing: 12 * planSheet.u
            NacText {
                width: parent.width
                size: 28 * planSheet.u
                color: Theme.ambiance(Style, "color_orange", "#F59E0B")
                visible: text !== ""
                wrapMode: Text.Wrap
                maximumLineCount: 100
                text: planSheet.plan ? String(planSheet.plan.errorMessage || "") : ""
            }
            NacText {
                width: parent.width
                size: 26 * planSheet.u
                color: Theme.ambiance(Style, "color_orange", "#F59E0B")
                visible: text !== ""
                wrapMode: Text.Wrap
                maximumLineCount: 100
                text: planSheet.detailLine()
            }
            NacText {
                width: parent.width
                size: 28 * planSheet.u
                color: Theme.ambiance(Style, "color_orange", "#F59E0B")
                visible: text !== ""
                wrapMode: Text.Wrap
                maximumLineCount: 100
                text: planSheet.plan && planSheet.plan.requires_reboot ? "A head-unit restart is required after these changes." : ""
            }
            Repeater {
                model: planSheet.steps
                NacText {
                    width: body.width
                    size: 28 * planSheet.u
                    wrapMode: Text.Wrap
                    maximumLineCount: 100
                    text: planSheet.stepLine(modelData, index)
                }
            }
            NacText {
                width: body.width
                size: 28 * planSheet.u
                visible: text !== ""
                wrapMode: Text.Wrap
                maximumLineCount: 10
                text: planSheet.plan && planSheet.plan.include_self === true ?
                      ("Then update Nactopus Store" + (planSheet.plan.manager_to ? " to " + planSheet.plan.manager_to : "") +
                       " separately after the package changes.") : ""
            }
            NacText {
                width: parent.width
                size: 26 * planSheet.u
                color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                visible: text !== ""
                wrapMode: Text.Wrap
                maximumLineCount: 100
                text: planSheet.warningLine()
            }
        }
    }
    NacScroller {
        list: bodyScroll
        line: 96 * planSheet.u
        anchors { top: bodyScroll.top; bottom: bodyScroll.bottom; right: parent.right }
        width: 110 * planSheet.u
    }
    Rectangle { width: parent.width; height: 2; anchors.bottom: actions.top; color: Theme.ambiance(Style, "color_1", "#2EA8E6") }
    Row {
        id: actions
        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter }
        height: 84 * planSheet.u
        spacing: 24 * planSheet.u
        LabelButton {
            visible: planSheet.stale || planSheet.blocked
            width: 260 * planSheet.u; height: parent.height
            text: "Review Again"
            enabled: planSheet.daemonOnline && !planSheet.busy
            onClicked: planSheet.reviewAgainRequested()
        }
        LabelButton {
            visible: !planSheet.blocked && !planSheet.stale
            width: 240 * planSheet.u; height: parent.height
            text: planSheet.busy ? "Applying..." : "Approve"
            enabled: planSheet.canApprove
            onClicked: planSheet.approveRequested()
        }
        LabelButton {
            width: 220 * planSheet.u; height: parent.height
            text: "Cancel"
            enabled: !planSheet.busy
            onClicked: planSheet.cancelRequested()
        }
    }
}
