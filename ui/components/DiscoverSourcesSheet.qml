// Native full-screen NacSheet presentation for browsing curated community sources.
import QtQuick 2.0
import QtQuick 2.0 as Quick
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: sheet
    anchors.fill: parent
    visible: open

    property bool open: false
    property var directorySources: []
    property var installedSources: []
    property bool loading: false
    property string errorText: ""
    property bool canEdit: false
    property real u: height > 0 ? height / 631 : 1

    signal refreshRequested()
    signal addSourceSelected(string url)
    signal closeRequested()

    readonly property var items: normalizedSources(directorySources)

    function trimmed(value) {
        return String(value === null || value === undefined ? "" : value).replace(/^\s+|\s+$/g, "")
    }

    function safeText(value) {
        if (typeof Theme !== "undefined" && Theme && Theme.sanitizeDetail)
            return Theme.sanitizeDetail(value)
        return trimmed(value)
    }

    function normalizedSources(list) {
        if (!list || typeof list.length !== "number") return []
        var out = []
        for (var i = 0; i < list.length; i++) {
            if (list[i] && typeof list[i] === "object") out.push(list[i])
        }
        return out
    }

    function itemUrl(src) {
        if (!src || typeof src !== "object") return ""
        if (src.url !== undefined && src.url !== null && trimmed(src.url) !== "") return trimmed(src.url)
        if (src.catalog_url !== undefined && src.catalog_url !== null && trimmed(src.catalog_url) !== "") return trimmed(src.catalog_url)
        if (src.source_url !== undefined && src.source_url !== null && trimmed(src.source_url) !== "") return trimmed(src.source_url)
        return ""
    }

    function canonicalUrl(value) {
        var s = trimmed(value)
        if (s === "") return ""
        var match = s.match(/^(https?:\/\/)([^\/]+)(.*)$/i)
        if (!match) return s.replace(/\/+$/g, "").toLowerCase()
        var path = String(match[3] || "").replace(/\/+$/g, "")
        return String(match[1]).toLowerCase() + String(match[2]).toLowerCase() + path
    }

    function isInstalled(url) {
        var target = canonicalUrl(url)
        if (target === "") return false
        var list = normalizedSources(installedSources)
        for (var i = 0; i < list.length; i++) {
            var row = list[i]
            var candidates = [row.url, row.catalog_url, row.source_url]
            for (var j = 0; j < candidates.length; j++) {
                var raw = trimmed(candidates[j])
                if (raw === "") continue
                if (raw === trimmed(url) || canonicalUrl(raw) === target) return true
            }
        }
        return false
    }

    function itemTitle(src) {
        if (!src || typeof src !== "object") return "Community source"
        var name = src.name !== undefined && src.name !== null ? safeText(src.name) : ""
        if (name !== "") return name
        var id = src.id !== undefined && src.id !== null ? safeText(src.id) : ""
        return id !== "" ? id : "Community source"
    }

    function authorLine(src) {
        if (!src || typeof src !== "object") return ""
        var author = src.author !== undefined && src.author !== null ? safeText(src.author) : ""
        return author !== "" ? ("by " + author) : ""
    }

    function descriptionLine(src) {
        if (!src || typeof src !== "object") return ""
        return src.description !== undefined && src.description !== null ? safeText(src.description) : ""
    }

    function tagsLine(src) {
        if (!src || typeof src !== "object" || src.tags === undefined || src.tags === null) return ""
        var tags = src.tags
        var parts = []
        if (typeof tags === "string") {
            var single = trimmed(tags)
            if (single !== "") parts.push(single)
        } else if (typeof tags.length === "number") {
            for (var i = 0; i < tags.length; i++) {
                var tag = trimmed(tags[i])
                if (tag !== "") parts.push(tag)
            }
        }
        return parts.join("  ·  ")
    }

    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", "#000000") }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }

    Item {
        id: header
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: Theme.ambiance(Style, "fcb_header_height", Theme.px(88, sheet.u))
        BackButton {
            id: backBtn
            width: ScreenInfo.dpiPx(80)
            height: parent.height
            onClicked: sheet.closeRequested()
            VerticalSeparator { anchors.right: parent.right; visible: !backBtn.pressed }
        }
        Label {
            anchors {
                left: backBtn.right
                leftMargin: Theme.ambiance(Style, "global_margin_4", 24)
                right: parent.right
                rightMargin: 24 * sheet.u
                verticalCenter: parent.verticalCenter
            }
            color: Theme.ambiance(Style, "global_header_font_color", "#FFFFFF")
            font.capitalization: Theme.ambiance(Style, "global_header_font_capitalize", Font.MixedCase)
            font.family: Theme.ambiance(Style, "global_header_font_family", "Peugeot")
            font.pixelSize: Theme.ambiance(Style, "global_header_font_size", 34 * sheet.u)
            font.weight: Font.Light
            textFormat: Text.PlainText
            elide: Text.ElideRight
            maximumLineCount: 1
            text: "Discover Sources"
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
            topMargin: 16 * sheet.u
            bottom: footerDivider.top
            left: parent.left
            right: parent.right
            leftMargin: 32 * sheet.u
            rightMargin: 120 * sheet.u
        }
        clip: true
        contentHeight: body.height + 24 * sheet.u
        boundsBehavior: Quick.Flickable.StopAtBounds

        Column {
            id: body
            width: bodyScroll.width
            spacing: 14 * sheet.u

            NacText {
                width: parent.width
                size: 24 * sheet.u
                color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                maximumLineCount: 3
                text: "Curated community sources. Preview each source and confirm its publisher before installing."
            }

            NacText {
                width: parent.width
                size: 26 * sheet.u
                color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                visible: sheet.loading
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                maximumLineCount: 3
                text: "Loading community sources..."
            }

            NacText {
                width: parent.width
                size: 26 * sheet.u
                color: Theme.ambiance(Style, "color_orange", "#F59E0B")
                visible: !sheet.loading && sheet.errorText !== ""
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                maximumLineCount: 6
                text: sheet.errorText
            }

            NacText {
                width: parent.width
                size: 26 * sheet.u
                color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                visible: !sheet.loading && sheet.errorText === "" && sheet.items.length === 0
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                maximumLineCount: 4
                text: "No community sources published yet. Pull refresh or add a source URL directly."
            }

            Repeater {
                model: sheet.items
                Item {
                    width: body.width
                    height: rowCol.height + 18 * sheet.u

                    Column {
                        id: rowCol
                        width: parent.width - controls.width - 16 * sheet.u
                        spacing: 5 * sheet.u

                        NacText {
                            width: parent.width
                            size: 30 * sheet.u
                            color: Theme.ambiance(Style, "color_text", "#FFFFFF")
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            text: sheet.itemTitle(modelData)
                        }

                        NacText {
                            width: parent.width
                            size: 22 * sheet.u
                            color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                            visible: text !== ""
                            textFormat: Text.PlainText
                            text: sheet.authorLine(modelData)
                        }

                        NacText {
                            width: parent.width
                            size: 24 * sheet.u
                            color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                            visible: text !== ""
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            maximumLineCount: 5
                            text: sheet.descriptionLine(modelData)
                        }

                        NacText {
                            width: parent.width
                            size: 22 * sheet.u
                            color: Theme.ambiance(Style, "color_1", "#2EA8E6")
                            visible: text !== ""
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            text: sheet.tagsLine(modelData)
                        }
                    }

                    Row {
                        id: controls
                        anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                        spacing: 8 * sheet.u

                        Rectangle {
                            visible: sheet.isInstalled(sheet.itemUrl(modelData))
                            width: addedLabel.implicitWidth + 28 * sheet.u
                            height: 48 * sheet.u
                            color: "transparent"
                            border.color: Theme.ambiance(Style, "color_1", "#2EA8E6")
                            NacText {
                                id: addedLabel
                                anchors.centerIn: parent
                                size: 22 * sheet.u
                                color: Theme.ambiance(Style, "color_1", "#2EA8E6")
                                text: "ADDED"
                            }
                        }

                        LabelButton {
                            visible: !sheet.isInstalled(sheet.itemUrl(modelData))
                            width: 160 * sheet.u
                            height: 64 * sheet.u
                            text: "Add"
                            enabled: sheet.canEdit && sheet.itemUrl(modelData) !== ""
                            onClicked: sheet.addSourceSelected(sheet.itemUrl(modelData))
                        }
                    }

                    Rectangle {
                        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                        height: 1
                        color: Theme.ambiance(Style, "color_3", "#334155")
                    }
                }
            }
        }
    }

    NacScroller {
        list: bodyScroll
        line: 96 * sheet.u
        anchors { top: bodyScroll.top; bottom: bodyScroll.bottom; right: parent.right }
        width: 110 * sheet.u
    }

    Rectangle {
        id: footerDivider
        width: parent.width
        height: 2
        anchors.bottom: actions.top
        color: Theme.ambiance(Style, "color_1", "#2EA8E6")
    }

    Row {
        id: actions
        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter }
        height: 84 * sheet.u
        spacing: 24 * sheet.u

        LabelButton {
            width: 260 * sheet.u
            height: parent.height
            text: sheet.loading ? "Refreshing..." : "Refresh"
            enabled: sheet.canEdit && !sheet.loading
            onClicked: sheet.refreshRequested()
        }
        LabelButton {
            width: 220 * sheet.u
            height: parent.height
            text: "Close"
            onClicked: sheet.closeRequested()
        }
    }
}
