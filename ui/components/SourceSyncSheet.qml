// Scrollable sync details popup for all configured package sources.
import QtQuick 2.0
import QtQuick 2.0 as Quick
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: syncSheet
    anchors.fill: parent
    visible: false

    property var sources: []
    property real u: height > 0 ? height / 631 : 1

    signal closeRequested()

    readonly property var sourceItems: normalizedSources(sources)

    onVisibleChanged: {
        if (visible && bodyScroll) bodyScroll.contentY = 0
    }

    function normalizedSources(list) {
        if (!list || typeof list.length !== "number") return []
        var out = []
        for (var i = 0; i < list.length; i++) {
            if (list[i] && typeof list[i] === "object") out.push(list[i])
        }
        return out
    }

    function hasTimestamp(value) {
        return !(value === null || value === undefined || value === "" || value === 0 || value === "0")
    }

    function sourceTitle(source) {
        if (!source || typeof source !== "object") return "Unknown source"
        var name = source.name ? Theme.sanitizeDetail(source.name) : ""
        var sid = source.id ? Theme.sanitizeDetail(source.id) : ""
        if (name !== "") return name
        if (sid !== "") return sid
        return "Unknown source"
    }

    function isSelfUpdateSource(source) {
        return !!(source && typeof source === "object" && source.id === "nactopus")
    }

    function isSelfUpdateCalmStatus(source) {
        if (!isSelfUpdateSource(source)) return false
        var code = String(source.error_code || "").toLowerCase()
        var st = String(source.status || "").toLowerCase()
        return code === "not_found" || code === "error" || st === "not_found" || st === "error" || st === "failed" || st === "stale"
    }

    function isOfficialSource(source) {
        if (!source || source.official !== true) return false
        return source.id === "nactopus" || source.id === "official"
    }

    function sourceRoleLabel(source) {
        if (isSelfUpdateSource(source)) return "System source"
        if (isOfficialSource(source)) return "OFFICIAL"
        return "COMMUNITY"
    }

    function sourceTrustLabel(source) {
        if (isSelfUpdateSource(source)) return "Store self-updates"
        if (Theme.isVerifiedSource(source)) return "Verified"
        if (source && source.verified !== true && (source.trusted_unsigned === true || source.install_allowed === true)) return "Unsigned"
        if (Theme.isTrustedUnsigned && Theme.isTrustedUnsigned(source)) return "Unsigned"
        if (Theme.isInstallAllowed && Theme.isInstallAllowed(source)) return "Unsigned"
        return "Browse-only"
    }

    function isNeverSynced(source) {
        if (!source || typeof source !== "object") return true
        var lastSuccess = hasTimestamp(source.last_success) ? source.last_success : source.last_success_ts
        var lastAttempt = hasTimestamp(source.last_attempt) ? source.last_attempt : source.last_attempt_ts
        if (hasTimestamp(lastSuccess) || hasTimestamp(lastAttempt)) return false
        var st = String(source.status || "").toLowerCase()
        return st === "" || st === "never"
    }

    function sourceStateLabel(source) {
        if (!source || typeof source !== "object") return "Never synced"
        if (source.enabled === false) {
            return isNeverSynced(source) ? "Disabled · Never synced" : "Disabled"
        }
        if (isSelfUpdateSource(source) && isSelfUpdateCalmStatus(source)) return "No update published yet"
        if (source.stale === true) return "Stale"
        if (source.error_code || source.error) return "Sync failed"
        if (isNeverSynced(source)) return "Never synced"
        var st = String(source.status || "").toLowerCase()
        if (st === "synced" || st === "ok") return "Synced"
        return Theme.sourceStatusText(source)
    }

    function sourceHasWarning(source) {
        if (!source || typeof source !== "object") return false
        if (source.enabled === false) return false
        if (isSelfUpdateSource(source) && isSelfUpdateCalmStatus(source)) return false
        if (source.key_changed === true) return true
        if (source.error_code === "key_changed" || source.error_code === "bad_signature") return true
        if (source.signature_status !== undefined && source.signature_status !== null) {
            var st = String(source.signature_status).toLowerCase()
            if (st === "invalid" || st === "bad" || st === "failed" || st === "error") return true
        }
        return source.stale === true || !!(source.error_code || source.error)
    }

    function sourceHeaderLine(source) {
        if (isSelfUpdateSource(source)) {
            return sourceTitle(source) + "  ·  System source  ·  Store self-updates  ·  " + sourceStateLabel(source)
        }
        return sourceTitle(source) + "  ·  " + sourceRoleLabel(source) + "  ·  " +
            sourceTrustLabel(source) + "  ·  " + sourceStateLabel(source)
    }

    function sourceTimesLine(source) {
        if (!source || typeof source !== "object") return "Last success: Never  ·  Last attempt: Never"
        var rawSuccess = hasTimestamp(source.last_success) ? source.last_success : source.last_success_ts
        var rawAttempt = hasTimestamp(source.last_attempt) ? source.last_attempt : source.last_attempt_ts
        var successText = Theme.formatUtcTimestamp(rawSuccess) || "Never"
        var attemptText = Theme.formatUtcTimestamp(rawAttempt) || "Never"
        return "Last success: " + successText + "  ·  Last attempt: " + attemptText
    }

    function sourceFailureReason(source) {
        if (!source || typeof source !== "object") return ""
        if (isSelfUpdateSource(source) && isSelfUpdateCalmStatus(source)) return ""
        var hasCode = source.error_code !== undefined && source.error_code !== null && String(source.error_code) !== ""
        var hasErr = source.error !== undefined && source.error !== null && String(source.error) !== ""
        if (!hasCode && !hasErr) return ""
        if (hasCode) {
            return Theme.describeResult({
                code: source.error_code,
                message: source.error || "",
                http_status: source.http_status,
                retry_after: source.retry_after
            })
        }
        return Theme.sanitizeDetail(source.error)
    }

    function sourceDetailLine(source) {
        if (!source || typeof source !== "object") return ""
        var parts = []
        if (isSelfUpdateSource(source)) {
            if (source.enabled === false) parts.push("Disabled — skipped during sync.")
            else if (isSelfUpdateCalmStatus(source)) parts.push("No update published yet.")
            else if (isNeverSynced(source)) parts.push("Store self-update source — checked when you refresh.")
            else parts.push("Store self-updates are kept separate from package catalogs.")
            return parts.join("  ")
        }
        if (source.enabled === false) {
            parts.push("Disabled — skipped during sync.")
        }
        if (source.stale === true) {
            parts.push("Stale cache — excluded from installs and updates; refresh to retry.")
        }
        var reason = sourceFailureReason(source)
        if (reason !== "") {
            parts.push("Failure: " + reason)
        }
        if (parts.length === 0 && isNeverSynced(source)) {
            parts.push("Never synced yet. Refresh while online to fetch catalog.")
        }
        if (parts.length === 0 && source.enabled !== false) {
            var count = typeof source.package_count === "number" ? source.package_count : 0
            parts.push(String(count) + (count === 1 ? " package indexed." : " packages indexed."))
        }
        if (source.enabled !== false && !Theme.isVerifiedSource(source)) {
            if (Theme.isTrustedUnsigned && Theme.isTrustedUnsigned(source))
                parts.push("Unsigned source trusted — packages can run privileged code.")
            else if (Theme.isInstallAllowed && Theme.isInstallAllowed(source))
                parts.push("Unsigned source allowed — packages can run privileged code.")
            else if (!source.error_code && !source.error)
                parts.push("Unsigned source — browse-only until approved.")
        }
        if (source.enabled !== false && Theme.isVerifiedSource(source) &&
            Theme.isInstallAllowed && !Theme.isInstallAllowed(source))
            parts.push("Installs and updates disabled by source policy.")
        return parts.join("  ")
    }

    function summaryLine(list) {
        var items = normalizedSources(list)
        if (items.length === 0) return "No sources configured."
        var officialCount = 0
        var communityCount = 0
        var issueCount = 0
        var disabledCount = 0
        for (var i = 0; i < items.length; i++) {
            var s = items[i]
            if (isOfficialSource(s)) officialCount++
            else communityCount++
            if (s.enabled === false) disabledCount++
            else if (isSelfUpdateSource(s) && isSelfUpdateCalmStatus(s)) continue
            else if (s.stale === true || s.error_code || s.error) issueCount++
        }
        var parts = []
        parts.push(String(items.length) + (items.length === 1 ? " source" : " sources"))
        if (officialCount > 0) parts.push(String(officialCount) + " official")
        parts.push(String(communityCount) + " community")
        if (issueCount > 0) parts.push(String(issueCount) + (issueCount === 1 ? " issue" : " issues"))
        if (disabledCount > 0) parts.push(String(disabledCount) + " disabled")
        return parts.join("  ·  ")
    }

    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", "#000000") }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }

    Item {
        id: header
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: Theme.ambiance(Style, "fcb_header_height", Theme.px(88, syncSheet.u))
        BackButton {
            id: backBtn
            width: ScreenInfo.dpiPx(80)
            height: parent.height
            onClicked: syncSheet.closeRequested()
            VerticalSeparator { anchors.right: parent.right; visible: !backBtn.pressed }
        }
        Label {
            anchors {
                left: backBtn.right
                leftMargin: Theme.ambiance(Style, "global_margin_4", 24)
                right: parent.right
                rightMargin: 24 * syncSheet.u
                verticalCenter: parent.verticalCenter
            }
            color: Theme.ambiance(Style, "global_header_font_color", "#FFFFFF")
            font.capitalization: Theme.ambiance(Style, "global_header_font_capitalize", Font.MixedCase)
            font.family: Theme.ambiance(Style, "global_header_font_family", "Peugeot")
            font.pixelSize: Theme.ambiance(Style, "global_header_font_size", 34 * syncSheet.u)
            font.weight: Font.Light
            textFormat: Text.PlainText
            elide: Text.ElideRight
            maximumLineCount: 1
            text: "Source Sync Details"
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
            topMargin: 16 * syncSheet.u
            bottom: footerDivider.top
            left: parent.left
            right: parent.right
            leftMargin: 32 * syncSheet.u
            rightMargin: 120 * syncSheet.u
        }
        clip: true
        contentHeight: body.height + 24 * syncSheet.u
        boundsBehavior: Quick.Flickable.StopAtBounds

        Column {
            id: body
            width: bodyScroll.width
            spacing: 14 * syncSheet.u

            NacText {
                width: parent.width
                size: 24 * syncSheet.u
                color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                maximumLineCount: 3
                text: syncSheet.summaryLine(syncSheet.sourceItems)
            }

            Repeater {
                model: syncSheet.sourceItems
                Item {
                    width: body.width
                    height: rowCol.height + 16 * syncSheet.u

                    Column {
                        id: rowCol
                        width: parent.width
                        spacing: 6 * syncSheet.u

                        NacText {
                            width: parent.width
                            size: 28 * syncSheet.u
                            color: Theme.ambiance(Style, "color_text", "#FFFFFF")
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            text: syncSheet.sourceHeaderLine(modelData)
                        }

                        NacText {
                            width: parent.width
                            size: 22 * syncSheet.u
                            color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            text: syncSheet.sourceTimesLine(modelData)
                        }

                        NacText {
                            width: parent.width
                            size: 22 * syncSheet.u
                            color: syncSheet.sourceHasWarning(modelData) ?
                                   Theme.ambiance(Style, "color_orange", "#F59E0B") :
                                   Theme.ambiance(Style, "color_info", "#A8B5C2")
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            maximumLineCount: 6
                            visible: text !== ""
                            text: syncSheet.sourceDetailLine(modelData)
                        }
                    }

                    Rectangle {
                        width: parent.width
                        height: 1
                        anchors.bottom: parent.bottom
                        color: Theme.ambiance(Style, "color_3", "#334155")
                    }
                }
            }
        }
    }

    NacScroller {
        list: bodyScroll
        line: 96 * syncSheet.u
        anchors { top: bodyScroll.top; bottom: bodyScroll.bottom; right: parent.right }
        width: 110 * syncSheet.u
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
        height: 84 * syncSheet.u
        spacing: 24 * syncSheet.u

        LabelButton {
            width: 220 * syncSheet.u
            height: parent.height
            text: "Close"
            onClicked: syncSheet.closeRequested()
        }
    }
}
