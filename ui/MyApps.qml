// Nactopus — shared native My Apps launcher component.
// Used by Store (embedded with snapshot) and by the generated Applications page.
// Installed apps are arbitrary QML and therefore trusted code: only install apps
// from publishers you trust. This file keeps the single shared model of launchable
// installed app rows from the daemon snapshot (no second app registry).
import QtQuick 2.0
import QtQuick 2.0 as Quick
import UiKit 1.0
import "NactopusTheme.js" as Theme
import "components"

Item {
    id: myApps
    anchors.fill: parent

    property var snapshot: null          // full daemon state snapshot or installed rows array
    property var polledSnapshot: null    // standalone Applications page fallback state
    property bool embedded: false        // true in the Applications tab (hides page Back)
    property bool shown: true
    property string installedRoot: "/opt/nactopus/packages"
    property string statusMessage: ""
    property string stateError: ""
    property string selectedKey: ""
    property var activeApp: null
    property var appsModel: []
    property int pollSeq: 0
    property real u: height > 0 ? height / 631 : 1

    signal closeRequested()

    readonly property bool hasSnapshot: snapshot !== null && snapshot !== undefined
    readonly property var sourceSnapshot: hasSnapshot ? snapshot : polledSnapshot
    readonly property bool hasApps: appsModel.length > 0

    onSnapshotChanged: refreshModel()
    onPolledSnapshotChanged: refreshModel()
    onInstalledRootChanged: refreshModel()
    onShownChanged: if (shown && !hasSnapshot) pollState()
    Component.onCompleted: {
        refreshModel()
        if (!hasSnapshot) pollState()
    }

    // ==================== Model & lifecycle ====================
    function idValid(id) {
        return typeof id === "string" && /^[a-z][a-z0-9_]{0,63}$/.test(id)
    }

    function entrypointValid(path) {
        if (typeof path !== "string" || path.length === 0 || path.length > 256) return false
        return /^payload\/(?:[A-Za-z0-9_][A-Za-z0-9._-]*\/)*[A-Za-z0-9_][A-Za-z0-9._-]*\.qml$/.test(path)
    }

    function rootValid(root) {
        if (typeof root !== "string" || root.length < 2 || root.charAt(0) !== "/") return false
        if (root.charAt(root.length - 1) === "/") return false
        if (root.indexOf("..") >= 0 || root.indexOf("//") >= 0) return false
        return /^\/[A-Za-z0-9._\/-]+$/.test(root)
    }

    function resolveEntrypoint(root, id, path) {
        if (!rootValid(root) || !idValid(id) || !entrypointValid(path)) return ""
        return "file://" + root + "/" + id + "/" + path
    }

    function cloneValue(value, depth) {
        if (value === null || typeof value !== "object") return value
        if (depth === undefined) depth = 0
        if (depth > 12) return null
        var i
        if (Array.isArray(value)) {
            var arr = []
            for (i = 0; i < value.length; i++) arr.push(cloneValue(value[i], depth + 1))
            return arr
        }
        var out = {}
        for (var k in value) {
            if (Object.prototype.hasOwnProperty.call(value, k)) out[k] = cloneValue(value[k], depth + 1)
        }
        return out
    }

    function freezeValue(value, depth) {
        if (value === null || typeof value !== "object") return value
        if (depth === undefined) depth = 0
        if (depth > 12) return value
        var i
        if (Array.isArray(value)) {
            for (i = 0; i < value.length; i++) freezeValue(value[i], depth + 1)
        } else {
            for (var k in value) {
                if (Object.prototype.hasOwnProperty.call(value, k)) freezeValue(value[k], depth + 1)
            }
        }
        try { if (Object.freeze) Object.freeze(value) } catch (e) {}
        return value
    }

    function readSettingsCopy(value) {
        var source = value && typeof value === "object" && !Array.isArray(value) ? value : {}
        return freezeValue(cloneValue(source, 0), 0)
    }

    function snapshotRows(snap) {
        if (Array.isArray(snap)) return snap
        if (snap && typeof snap === "object" && Array.isArray(snap.installed)) return snap.installed
        return []
    }

    function deviceCompatible(row, snap) {
        if (!snap || typeof snap !== "object" || Array.isArray(snap)) return true
        var device = snap.device
        if (!device || typeof device !== "object") return true
        var i
        if (Array.isArray(row.firmware) && row.firmware.length > 0) {
            var fw = typeof device.firmware === "string" ? device.firmware : ""
            if (!fw || fw === "unknown" || fw === "Unknown") return false
            if (row.firmware.indexOf(fw) < 0) return false
        }
        if (Array.isArray(row.hardware) && row.hardware.length > 0) {
            var tags = Array.isArray(device.hardware) ? device.hardware : []
            var hit = false
            for (i = 0; i < row.hardware.length; i++) {
                if (tags.indexOf(row.hardware[i]) >= 0) { hit = true; break }
            }
            if (!hit) return false
        }
        return true
    }

    function isLaunchableRow(row, snap, root) {
        if (!row || typeof row !== "object" || Array.isArray(row)) return false
        if (row.enabled !== true) return false
        if (row.quarantined === true || row.healthy === false) return false
        if (row.compatible === false) return false
        if (row.compatibility && row.compatibility.compatible === false) return false
        if (row.example === true) return false
        if (row.category !== "app") return false
        // The daemon sets launchable only after resolving installedRoot/id and
        // verifying a regular .qml payload entrypoint with no symlink components
        // or escapes. QML cannot lstat links; never bypass this flag.
        if (row.launchable !== true) return false
        if (!idValid(row.id) || !entrypointValid(row.entrypoint)) return false
        if (!deviceCompatible(row, snap)) return false
        if (resolveEntrypoint(root, row.id, row.entrypoint) === "") return false
        return true
    }

    function rowKey(row) {
        if (!row || typeof row !== "object") return ""
        return String(row.source_id || "") + "|" + String(row.id || "")
    }

    function rowSignature(row) {
        if (!row) return ""
        return String(row.id || "") + "|" + String(row.version || "") + "|" +
               String(row.entrypoint || "") + "|" + String(row.source_id || "") + "|" +
               String(row.sha256 || "")
    }

    function buildModel(snap, root) {
        var rows = snapshotRows(snap)
        var out = []
        var seen = {}
        for (var i = 0; i < rows.length; i++) {
            var row = rows[i]
            if (!isLaunchableRow(row, snap, root)) continue
            var key = rowKey(row)
            if (seen[key] === true) continue
            seen[key] = true
            var name = typeof row.name === "string" && row.name.replace(/^\s+|\s+$/g, "") !== "" ? row.name : row.id
            var version = typeof row.version === "string" ? row.version : ""
            out.push({
                id: row.id,
                source_id: typeof row.source_id === "string" ? row.source_id : "",
                key: key,
                name: name,
                version: version,
                entrypoint: row.entrypoint,
                url: resolveEntrypoint(root, row.id, row.entrypoint),
                settings: readSettingsCopy(row.settings_values),
                signature: rowSignature(row)
            })
        }
        out.sort(function(a, b) {
            var an = String(a.name || "").toLowerCase()
            var bn = String(b.name || "").toLowerCase()
            if (an < bn) return -1
            if (an > bn) return 1
            if (a.id < b.id) return -1
            if (a.id > b.id) return 1
            return 0
        })
        return out
    }

    function findAppByKey(list, key) {
        if (!Array.isArray(list) || !key) return null
        for (var i = 0; i < list.length; i++) {
            if (list[i] && list[i].key === key) return list[i]
        }
        return null
    }

    function isBusyFor(snap, id) {
        if (!snap || typeof snap !== "object" || Array.isArray(snap) || !id) return false
        if (snap.busy_pkg === id) return true
        var job = snap.active_job
        if (job && typeof job === "object" && job.package === id) {
            var act = String(job.action || "")
            if (act === "" || act === "update" || act === "uninstall" || act === "disable" || act === "install")
                return true
        }
        var q = Array.isArray(snap.queue) ? snap.queue : []
        for (var i = 0; i < q.length; i++) {
            var item = q[i]
            if (item && typeof item === "object" && item.package === id) {
                var qact = String(item.action || item.job_action || "")
                if (qact === "" || qact === "update" || qact === "uninstall" || qact === "disable" || qact === "install")
                    return true
            }
        }
        return false
    }

    function restoreListFocus() {
        try {
            if (typeof appList !== "undefined" && appList) appList.forceActiveFocus()
        } catch (e) {}
    }

    function closeAppWithMessage(message) {
        statusMessage = String(message || "")
        activeApp = null
        restoreListFocus()
    }

    function refreshModel() {
        var snap = (snapshot !== null && snapshot !== undefined) ? snapshot : polledSnapshot
        var next = buildModel(snap, installedRoot)
        appsModel = next
        if (activeApp) {
            var current = findAppByKey(next, activeApp.key)
            if (!current)
                closeAppWithMessage("App is no longer available.")
            else if (current.signature !== activeApp.signature)
                closeAppWithMessage("App changed; launch it again.")
            else if (isBusyFor(snap, activeApp.id))
                closeAppWithMessage("App is being updated.")
        }
    }

    function launchRow(row) {
        if (!row || typeof row !== "object") return false
        var key = typeof row.key === "string" && row.key !== "" ? row.key : rowKey(row)
        var current = findAppByKey(appsModel, key)
        if (!current) return false
        if (typeof row.signature === "string" && row.signature !== current.signature) return false
        selectedKey = current.key
        statusMessage = ""
        activeApp = current
        return true
    }

    function closeApp() {
        if (!activeApp) return
        activeApp = null
        restoreListFocus()
    }

    function handleLoadFailed(message) {
        statusMessage = String(message || "App failed to load.")
    }

    function acceptState(parsed) {
        if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return false
        polledSnapshot = parsed
        stateError = ""
        return true
    }

    function pollState() {
        if (!myApps.shown) return
        if (myApps.hasSnapshot) return
        try {
            var seq = myApps.pollSeq + 1
            myApps.pollSeq = seq
            var r = new XMLHttpRequest()
            r.onreadystatechange = function() {
                try {
                    if (r.readyState !== XMLHttpRequest.DONE) return
                    if (seq !== myApps.pollSeq) return
                    if (r.status >= 400 || !r.responseText) {
                        if (!myApps.polledSnapshot) myApps.stateError = "Waiting for Nactopus state."
                        return
                    }
                    var parsed = JSON.parse(r.responseText)
                    if (!myApps.acceptState(parsed) && !myApps.polledSnapshot)
                        myApps.stateError = "Waiting for Nactopus state."
                } catch (err) {
                    if (!myApps.polledSnapshot) myApps.stateError = "Waiting for Nactopus state."
                }
            }
            r.open("GET", "file:///tmp/nactopus/state.json")
            r.send()
        } catch (e) {
            if (!myApps.polledSnapshot) myApps.stateError = "Waiting for Nactopus state."
        }
    }

    // ==================== UI ====================
    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", "#000000") }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }

    Item {
        id: header
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: Theme.ambiance(Style, "fcb_header_height", Theme.px(88, myApps.u))

        BackButton {
            id: backArrow
            visible: !myApps.embedded
            width: ScreenInfo.dpiPx(80)
            height: parent.height
            onClicked: myApps.closeRequested()
            VerticalSeparator { anchors.right: parent.right; visible: !backArrow.pressed }
        }
        NacText {
            id: heading
            x: myApps.embedded ? Theme.ambiance(Style, "global_margin_4", 24) : backArrow.width + Theme.ambiance(Style, "global_margin_4", 24)
            width: rightNote.left - x - 12 * myApps.u
            anchors.verticalCenter: parent.verticalCenter
            size: 42 * myApps.u
            text: "My Apps"
        }
        NacText {
            id: rightNote
            anchors { right: parent.right; rightMargin: Theme.ambiance(Style, "global_margin_4", 24); verticalCenter: parent.verticalCenter }
            width: 180 * myApps.u
            horizontalAlignment: Text.AlignRight
            size: 24 * myApps.u
            color: Theme.ambiance(Style, "color_info", "#A8B5C2")
            text: myApps.appsModel.length === 1 ? "1 app" : myApps.appsModel.length + " apps"
        }
        Rectangle {
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: Theme.ambiance(Style, "global_header_bottom_line_height", 2)
            color: Theme.ambiance(Style, "global_header_bottom_line_color", "#2EA8E6")
        }
    }

    NacText {
        id: statusNote
        anchors { top: header.bottom; left: parent.left; right: parent.right; leftMargin: 24 * myApps.u; rightMargin: 24 * myApps.u; topMargin: 8 * myApps.u }
        height: visible ? 40 * myApps.u : 0
        visible: myApps.statusMessage !== "" && myApps.activeApp === null
        color: Theme.ambiance(Style, "color_orange", "#F59E0B")
        size: 24 * myApps.u
        text: myApps.statusMessage
    }

    Quick.ListView {
        id: appList
        anchors {
            top: statusNote.visible ? statusNote.bottom : header.bottom
            bottom: parent.bottom
            left: parent.left
            right: parent.right
            leftMargin: 24 * myApps.u
            rightMargin: bar.needed ? bar.width : 24 * myApps.u
        }
        clip: true
        focus: true
        boundsBehavior: Quick.Flickable.StopAtBounds
        model: myApps.appsModel
        delegate: Item {
            id: appRow
            width: appList.width
            height: 108 * myApps.u
            property var appItem: modelData && typeof modelData === "object" ? modelData : ({})

            Rectangle {
                anchors.fill: parent
                color: touch.pressed ? Theme.ambiance(Style, "global_button_background_color_down", "#1E3A5F") :
                       (myApps.selectedKey === appRow.appItem.key ? Theme.ambiance(Style, "color_3", "#334155") : "transparent")
            }
            MouseArea {
                id: touch
                anchors.fill: parent
                onClicked: myApps.launchRow(appRow.appItem)
            }
            Column {
                anchors { left: parent.left; leftMargin: 16 * myApps.u; right: openNote.left; rightMargin: 12 * myApps.u; verticalCenter: parent.verticalCenter }
                NacText {
                    width: parent.width
                    size: 34 * myApps.u
                    text: appRow.appItem.name || appRow.appItem.id || ""
                }
                NacText {
                    width: parent.width
                    size: 24 * myApps.u
                    color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                    text: (appRow.appItem.version || "") + (appRow.appItem.source_id !== "" ? "  ·  " + appRow.appItem.source_id : "")
                }
            }
            NacText {
                id: openNote
                anchors { right: parent.right; rightMargin: 20 * myApps.u; verticalCenter: parent.verticalCenter }
                size: 28 * myApps.u
                color: Theme.ambiance(Style, "color_1", "#2EA8E6")
                text: "Launch"
            }
            Rectangle {
                width: parent.width
                height: 1
                anchors.bottom: parent.bottom
                color: Theme.ambiance(Style, "color_3", "#334155")
            }
        }
    }
    NacScroller {
        id: bar
        list: appList
        line: 108 * myApps.u
        anchors { top: appList.top; bottom: appList.bottom; right: parent.right }
        width: 110 * myApps.u
    }

    Item {
        id: emptyState
        anchors { top: appList.top; bottom: parent.bottom; left: parent.left; right: parent.right; leftMargin: 24 * myApps.u; rightMargin: 24 * myApps.u }
        visible: !myApps.hasApps && myApps.activeApp === null
        NacText {
            id: emptyTitle
            anchors { top: parent.top; topMargin: 90 * myApps.u; left: parent.left; right: parent.right }
            horizontalAlignment: Text.AlignHCenter
            size: 40 * myApps.u
            text: "No apps to launch"
        }
        NacText {
            anchors { top: emptyTitle.bottom; topMargin: 24 * myApps.u; left: parent.left; right: parent.right }
            horizontalAlignment: Text.AlignHCenter
            size: 28 * myApps.u
            maximumLineCount: 5
            wrapMode: Text.WordWrap
            color: Theme.ambiance(Style, "color_info", "#A8B5C2")
            text: "Install or enable a compatible app in Nactopus.\nArbitrary QML is trusted code — only install apps from publishers you trust."
        }
        NacText {
            anchors { top: emptyTitle.bottom; topMargin: 150 * myApps.u; left: parent.left; right: parent.right }
            visible: myApps.stateError !== ""
            horizontalAlignment: Text.AlignHCenter
            size: 24 * myApps.u
            color: Theme.ambiance(Style, "color_orange", "#F59E0B")
            text: myApps.stateError
        }
    }

    AppHost {
        id: appHost
        anchors.fill: parent
        active: myApps.activeApp !== null
        installedRoot: myApps.installedRoot
        packageId: myApps.activeApp ? String(myApps.activeApp.id || "") : ""
        packageName: myApps.activeApp ? String(myApps.activeApp.name || "") : ""
        entrypoint: myApps.activeApp ? String(myApps.activeApp.entrypoint || "") : ""
        settings: myApps.activeApp ? myApps.activeApp.settings : ({})
        onCloseRequested: myApps.closeApp()
        onLoadFailed: myApps.handleLoadFailed(message)
    }

    Timer {
        interval: 2500
        repeat: true
        running: myApps.shown && !myApps.hasSnapshot
        onTriggered: myApps.pollState()
    }
}
