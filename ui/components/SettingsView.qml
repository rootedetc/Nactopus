// Native QtQuick 2.0 / UiKit 1.0 Settings view for Nactopus Store.
// Separates real daemon actions from live status and read-only system information.
import QtQuick 2.0
import QtQuick 2.0 as Quick
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: view
    property real u: 1
    property var stateData: ({})
    property var deviceInfo: ({})
    property var rescueInfo: ({})
    property var officialSource: ({})
    property var selfUpdateInfo: ({})
    property var sourcesList: []
    property var mediaCache: ({})
    property var activeJob: null
    property var queueList: []
    property string storagePolicyText: "Minimal storage use — no local logs or backups"
    property bool daemonOnline: false
    property bool isOnline: false
    property bool canEdit: false
    property bool busy: false
    property bool tweaksDisabled: false
    property bool pendingReboot: false
    property bool actionableSelfUpdate: false
    property bool reinstallRequired: false

    signal checkUpdateRequested()
    signal selfUpdateRequested()
    signal reinstallDetailsRequested()
    signal syncRequested()
    signal clearMediaRequested()
    signal clearQueueRequested()

    readonly property real rowHeight: Math.round(92 * u)
    readonly property real sectionGap: Math.round(24 * u)
    readonly property real sideMargin: Math.round(24 * u)
    readonly property int cachedIconCount: view.countObjectKeys(view.mediaCache)
    readonly property int enabledSourceCount: view.countEnabledSources(view.sourcesList)
    readonly property int totalSourceCount: (view.sourcesList && view.sourcesList.length) ? view.sourcesList.length : (view.officialSource && view.officialSource.url ? 1 : 0)

    function countObjectKeys(obj) {
        if (!obj || typeof obj !== "object") return 0
        var count = 0
        for (var k in obj) {
            if (Object.prototype.hasOwnProperty.call(obj, k) && obj[k]) count++
        }
        return count
    }

    function countEnabledSources(list) {
        if (!list || !list.length) return (view.officialSource && view.officialSource.enabled !== false && view.officialSource.url) ? 1 : 0
        var count = 0
        for (var i = 0; i < list.length; i++) {
            if (list[i] && list[i].enabled !== false) count++
        }
        return count
    }

    function versionSummary() {
        var cur = (view.stateData && view.stateData.nactopus_version) ? ("v" + view.stateData.nactopus_version) : "Version unknown"
        var su = view.selfUpdateInfo || ({})
        if (view.reinstallRequired)
            return cur + "  ·  Reinstall required for v" + (su.version || "?")
        if (view.actionableSelfUpdate)
            return cur + "  ·  Update v" + (su.version || "") + " available"
        if (su.error)
            return cur + "  ·  " + String(su.error)
        if (su.checked === true)
            return cur + "  ·  Up to date"
        return cur + "  ·  Not checked yet"
    }

    function syncSummary() {
        var src = view.officialSource || ({})
        var status = Theme.sourceStatusText(src)
        var last = Theme.formatUtcTimestamp(src.last_success)
        var counts = view.totalSourceCount > 0 ? (view.enabledSourceCount + "/" + view.totalSourceCount + " sources enabled") : "No sources configured"
        return status + "  ·  " + counts + "  ·  Last sync: " + last
    }

    function cacheSummary() {
        var count = view.cachedIconCount
        var label = count === 1 ? "1 cached icon" : (count + " cached icons")
        return label + "  ·  Temporary memory (/tmp/nactopus/img)"
    }

    function queueSummary() {
        var qLen = (view.queueList && view.queueList.length) ? view.queueList.length : 0
        if (view.activeJob && qLen > 0) return "Active job running  ·  " + qLen + " queued"
        if (view.activeJob) return "Active job running"
        if (qLen > 0) return qLen + (qLen === 1 ? " job queued" : " jobs queued")
        return "Idle — no queued jobs"
    }

    function connectionSummary() {
        if (!view.daemonOnline) return "Daemon offline"
        if (!view.isOnline) return "Daemon online  ·  No network"
        return "Online"
    }

    function rescueSummary() {
        var parts = []
        if (view.pendingReboot) parts.push("Reboot pending")
        parts.push(view.tweaksDisabled ? "Safe mode" : "Active")
        parts.push("Boots " + ((view.rescueInfo && view.rescueInfo.boot_count) ? view.rescueInfo.boot_count : 0))
        return parts.join("  ·  ")
    }

    function backupSummary() {
        var r = view.rescueInfo || ({})
        if (r.backup_available === true) return "Available"
        return r.last_backup ? String(r.last_backup) : "Disabled (minimal NAND)"
    }

    function deviceSummary() {
        var d = view.deviceInfo || ({})
        var parts = []
        if (d.wave) parts.push(String(d.wave))
        if (d.firmware) parts.push(String(d.firmware))
        if (d.hardware && d.hardware.length > 0) parts.push(d.hardware.join(", "))
        return parts.length > 0 ? parts.join("  ·  ") : "Unknown"
    }

    Quick.Flickable {
        id: scroll
        anchors {
            top: parent.top
            bottom: parent.bottom
            left: parent.left
            right: parent.right
            leftMargin: view.sideMargin
            rightMargin: scrollbar.needed ? scrollbar.width : view.sideMargin
        }
        clip: true
        contentWidth: width
        contentHeight: contentColumn.height + Math.round(28 * view.u)
        boundsBehavior: Quick.Flickable.StopAtBounds

        Column {
            id: contentColumn
            width: scroll.width
            spacing: 0

            // ==================== UPDATES & ACTIONS ====================
            Item {
                width: parent.width
                height: Math.round(52 * view.u)
                NacText {
                    anchors { left: parent.left; bottom: parent.bottom; bottomMargin: Math.round(8 * view.u) }
                    size: 22 * view.u
                    color: Theme.ambiance(Style, "color_1", "#2EA8E6")
                    text: "UPDATES & ACTIONS"
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            Item {
                width: parent.width
                height: view.rowHeight
                Column {
                    anchors { left: parent.left; right: storeActionButtons.left; rightMargin: Math.round(16 * view.u); verticalCenter: parent.verticalCenter }
                    spacing: Math.round(4 * view.u)
                    NacText {
                        width: parent.width
                        size: 32 * view.u
                        text: "Nactopus Store"
                    }
                    NacText {
                        width: parent.width
                        size: 23 * view.u
                        color: (view.reinstallRequired || (view.selfUpdateInfo && view.selfUpdateInfo.error)) ? Theme.ambiance(Style, "color_orange", "#F59E0B") : Theme.ambiance(Style, "color_info", "#A8B5C2")
                        text: view.versionSummary()
                    }
                }
                Row {
                    id: storeActionButtons
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    height: parent.height
                    spacing: Math.round(8 * view.u)
                    LabelButton {
                        width: Math.round(180 * view.u)
                        height: parent.height
                        text: "Check"
                        enabled: view.canEdit
                        onClicked: view.checkUpdateRequested()
                    }
                    LabelButton {
                        visible: view.reinstallRequired
                        width: Math.round(180 * view.u)
                        height: parent.height
                        text: "Details"
                        onClicked: view.reinstallDetailsRequested()
                    }
                    LabelButton {
                        visible: view.actionableSelfUpdate
                        width: Math.round(180 * view.u)
                        height: parent.height
                        text: "Update"
                        enabled: view.canEdit
                        onClicked: view.selfUpdateRequested()
                    }
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            Item {
                width: parent.width
                height: view.rowHeight
                Column {
                    anchors { left: parent.left; right: syncActionBtn.left; rightMargin: Math.round(16 * view.u); verticalCenter: parent.verticalCenter }
                    spacing: Math.round(4 * view.u)
                    NacText {
                        width: parent.width
                        size: 32 * view.u
                        text: "Repository Sync"
                    }
                    NacText {
                        width: parent.width
                        size: 23 * view.u
                        color: (view.officialSource && (view.officialSource.stale || view.officialSource.error || view.officialSource.error_code)) ? Theme.ambiance(Style, "color_orange", "#F59E0B") : Theme.ambiance(Style, "color_info", "#A8B5C2")
                        text: view.syncSummary()
                    }
                }
                LabelButton {
                    id: syncActionBtn
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    width: Math.round(180 * view.u)
                    height: parent.height
                    text: "Refresh"
                    enabled: view.canEdit
                    onClicked: view.syncRequested()
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            // ==================== STORAGE & CACHE ====================
            Item {
                width: parent.width
                height: Math.round(52 * view.u) + view.sectionGap
                NacText {
                    anchors { left: parent.left; bottom: parent.bottom; bottomMargin: Math.round(8 * view.u) }
                    size: 22 * view.u
                    color: Theme.ambiance(Style, "color_1", "#2EA8E6")
                    text: "STORAGE & CACHE"
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            Item {
                width: parent.width
                height: view.rowHeight
                Column {
                    anchors { left: parent.left; right: clearMediaBtn.left; rightMargin: Math.round(16 * view.u); verticalCenter: parent.verticalCenter }
                    spacing: Math.round(4 * view.u)
                    NacText {
                        width: parent.width
                        size: 32 * view.u
                        text: "Icon Cache"
                    }
                    NacText {
                        width: parent.width
                        size: 23 * view.u
                        color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                        text: view.cacheSummary()
                    }
                }
                LabelButton {
                    id: clearMediaBtn
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    width: Math.round(260 * view.u)
                    height: parent.height
                    text: "Clear Cache"
                    enabled: view.daemonOnline && view.cachedIconCount > 0
                    onClicked: view.clearMediaRequested()
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            Item {
                width: parent.width
                height: view.rowHeight
                Column {
                    anchors { left: parent.left; right: clearQueueBtn.left; rightMargin: Math.round(16 * view.u); verticalCenter: parent.verticalCenter }
                    spacing: Math.round(4 * view.u)
                    NacText {
                        width: parent.width
                        size: 32 * view.u
                        text: "Job Queue"
                    }
                    NacText {
                        width: parent.width
                        size: 23 * view.u
                        color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                        text: view.queueSummary()
                    }
                }
                LabelButton {
                    id: clearQueueBtn
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    visible: view.queueList && view.queueList.length > 0
                    width: visible ? Math.round(220 * view.u) : 0
                    height: parent.height
                    text: "Clear Queue"
                    enabled: view.daemonOnline
                    onClicked: view.clearQueueRequested()
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            Item {
                width: parent.width
                height: Math.round(76 * view.u)
                NacText {
                    anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.34
                    size: 28 * view.u
                    text: "Local Storage"
                }
                NacText {
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.64
                    horizontalAlignment: Text.AlignRight
                    size: 23 * view.u
                    color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                    text: view.storagePolicyText
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            // ==================== STATUS & SAFETY ====================
            Item {
                width: parent.width
                height: Math.round(52 * view.u) + view.sectionGap
                NacText {
                    anchors { left: parent.left; bottom: parent.bottom; bottomMargin: Math.round(8 * view.u) }
                    size: 22 * view.u
                    color: Theme.ambiance(Style, "color_1", "#2EA8E6")
                    text: "STATUS & SAFETY"
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            Item {
                width: parent.width
                height: Math.round(76 * view.u)
                NacText {
                    anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.34
                    size: 28 * view.u
                    text: "Connection"
                }
                NacText {
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.64
                    horizontalAlignment: Text.AlignRight
                    size: 23 * view.u
                    color: (view.daemonOnline && view.isOnline) ? Theme.ambiance(Style, "color_info", "#A8B5C2") : Theme.ambiance(Style, "color_orange", "#F59E0B")
                    text: view.connectionSummary()
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            Item {
                width: parent.width
                height: Math.round(76 * view.u)
                NacText {
                    anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.34
                    size: 28 * view.u
                    text: "Boot Rescue"
                }
                NacText {
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.64
                    horizontalAlignment: Text.AlignRight
                    size: 23 * view.u
                    color: (view.tweaksDisabled || view.pendingReboot) ? Theme.ambiance(Style, "color_orange", "#F59E0B") : Theme.ambiance(Style, "color_info", "#A8B5C2")
                    text: view.rescueSummary()
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            Item {
                width: parent.width
                height: Math.round(76 * view.u)
                NacText {
                    anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.34
                    size: 28 * view.u
                    text: "Backups"
                }
                NacText {
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.64
                    horizontalAlignment: Text.AlignRight
                    size: 23 * view.u
                    color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                    text: view.backupSummary()
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            // ==================== SYSTEM & ABOUT ====================
            Item {
                width: parent.width
                height: Math.round(52 * view.u) + view.sectionGap
                NacText {
                    anchors { left: parent.left; bottom: parent.bottom; bottomMargin: Math.round(8 * view.u) }
                    size: 22 * view.u
                    color: Theme.ambiance(Style, "color_1", "#2EA8E6")
                    text: "SYSTEM & ABOUT"
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            Item {
                width: parent.width
                height: Math.round(76 * view.u)
                NacText {
                    anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.34
                    size: 28 * view.u
                    text: "Head Unit"
                }
                NacText {
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.64
                    horizontalAlignment: Text.AlignRight
                    size: 23 * view.u
                    color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                    text: view.deviceSummary()
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            Item {
                width: parent.width
                height: Math.round(76 * view.u)
                NacText {
                    anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.28
                    size: 28 * view.u
                    text: "Official Feed"
                }
                NacText {
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.70
                    horizontalAlignment: Text.AlignRight
                    size: 22 * view.u
                    color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                    text: (view.officialSource && view.officialSource.url) ? String(view.officialSource.url) : ((view.stateData && view.stateData.repo_url) ? String(view.stateData.repo_url) : "Not configured")
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            Item {
                width: parent.width
                height: Math.round(76 * view.u)
                NacText {
                    anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.34
                    size: 28 * view.u
                    text: "Diagnostics"
                }
                NacText {
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.64
                    horizontalAlignment: Text.AlignRight
                    size: 23 * view.u
                    color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                    text: "SSH: tools/deploy.py diag"
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.ambiance(Style, "color_3", "#334155")
                }
            }

            Item {
                width: parent.width
                height: Math.round(64 * view.u)
                NacText {
                    anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter }
                    size: 20 * view.u
                    color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                    text: "Boot and timeout preferences are read from /opt/nactopus/etc/nactopus.conf (read-only in UI)."
                }
            }
        }
    }

    NacScroller {
        id: scrollbar
        list: scroll
        line: view.rowHeight
        anchors { top: scroll.top; bottom: scroll.bottom; right: parent.right }
        width: Math.round(110 * view.u)
    }
}
