// Nactopus — Native Homebrew Store & Tweak Manager for PSA NAC Wave 3/4.
// Loaded from Applications > Connectivity; binds to /tmp/nactopus/state.json & /tmp/nactopus/req.
import QtQuick 2.0
import QtQuick 2.0 as Quick
import UiKit 1.0
import "NactopusTheme.js" as Theme
import "components"

Item {
    id: app
    signal closeRequested()
    property bool shown: true

    readonly property real u: bodyArea.height / 631
    property string activeTab: "store"        // "store" | "manage" | "sources" | "settings"
    property bool addSourceOpen: false
    property string selectedSourceScope: "all"
    readonly property var sourcesList: (stateData && stateData.sources) ? stateData.sources : []
    property string selectedCategory: "All"   // "All" | "app" | "interface" | "audio" | "camera" | "utility"

    // Daemon state loaded from /tmp/nactopus/state.json
    property var stateData: ({
        online: false,
        daemon_alive: false,
        heartbeat_ts: 0,
        nactopus_version: "0.1.0",
        repo_url: "https://repo.nactopus.org/index.json",
        device: { wave: "Wave 4", firmware: "Unknown", hardware: [] },
        rescue: { backup_available: false, available: false, boot_count: 0, overlay_disabled: false, tweaks_disabled: false, last_backup: "Never", partition_ok: true },
        sources: [],
        catalog: [],
        installed: [],
        busy: false,
        busy_pkg: "",
        last_status: "",
        last_request: { id: "", action: "", ok: true, error: "" }
    })

    property var selectedPkg: null            // Opens PackageDetailSheet when non-null
    property var configuringPkg: null         // Opens DynamicSettingsView when non-null
    property bool busyGlobal: false
    property string pendingRequestId: ""
    property string pendingPackageId: ""
    property string pendingAction: ""
    property int pendingSettingsRev: -1
    property bool pendingAcked: false
    property bool daemonOnline: false
    property double lastHeartbeat: -1
    property double lastHeartbeatAt: 0
    property int pollFailures: 0
    property int pollSequence: 0
    property string lastErrorReqId: ""
    readonly property bool backupReady: {
        var rescue = stateData.rescue
        return !!(rescue && (rescue.backup_available !== undefined ? rescue.backup_available :
                            (rescue.last_backup && rescue.last_backup !== "Never")))
    }
    property string lastError: ""
    property string toastMessage: ""

    readonly property bool isOnline: !!(stateData && stateData.online)
    readonly property bool tweaksDisabled: !!(stateData && stateData.rescue && stateData.rescue.tweaks_disabled)
    readonly property var catalogList: (stateData && stateData.catalog) ? stateData.catalog : []
    readonly property var installedList: (stateData && stateData.installed) ? stateData.installed : []

    function installedIdList() {
        var ids = []
        for (var i = 0; i < installedList.length; i++) ids.push(installedList[i].id)
        return ids
    }

    function anyRebootNeeded() {
        for (var i = 0; i < installedList.length; i++) {
            if (installedList[i].reboot_needed) return true
        }
        return false
    }

    function filteredCatalog() {
        var out = []
        for (var i = 0; i < catalogList.length; i++) {
            var item = catalogList[i]
            if (selectedSourceScope === "official" && item.official !== true) continue
            if (selectedSourceScope === "thirdparty" && item.official !== false) continue
            if (selectedCategory === "All" || (item.category || "").toLowerCase() === selectedCategory.toLowerCase())
                out.push(catalogList[i])
        }
        return out
    }

    // ==================== FILE IPC (/tmp/nactopus) ====================
    function findInstalledById(pkgId) {
        for (var i = 0; i < installedList.length; i++)
            if (installedList[i].id === pkgId) return installedList[i]
        return null
    }

    function syncOpenSheets(saved, donePkg, doneRev) {
        if (app.selectedPkg) {
            var selId = app.selectedPkg.id
            var origin = app.selectedPkg.source_id
            var latest = findInstalledById(selId)
            if (origin && latest && latest.source_id !== origin) latest = null
            for (var i = 0; i < app.catalogList.length; i++) {
                if (app.catalogList[i].id === selId && (!origin || app.catalogList[i].source_id === origin)) {
                    latest = app.catalogList[i]
                    break
                }
            }
            if (JSON.stringify(app.selectedPkg) !== JSON.stringify(latest)) app.selectedPkg = latest
        }
        if (app.configuringPkg) {
            if (saved && app.configuringPkg.id === donePkg && settingsView.draftRevision === doneRev)
                settingsView.dirty = false
            var current = findInstalledById(app.configuringPkg.id)
            if (saved || JSON.stringify(app.configuringPkg) !== JSON.stringify(current))
                app.configuringPkg = current
        }
    }

    function clearPending() {
        ackTimeout.stop()
        execTimeout.stop()
        app.pendingRequestId = ""
        app.pendingPackageId = ""
        app.pendingAction = ""
        app.pendingSettingsRev = -1
        app.pendingAcked = false
        app.busyGlobal = !!(app.stateData.busy || app.stateData.busy_pkg)
    }

    function feedbackFor(donePkg, message) {
        if (app.selectedPkg && app.selectedPkg.id === donePkg)
            detailSheet.statusMessage = message
        if (app.configuringPkg && app.configuringPkg.id === donePkg)
            settingsView.feedback = message
    }

    function failPending(message) {
        if (!app.pendingRequestId) return
        if (app.pendingAction === "source_add") addSourceSheet.errorMessage = message
        app.lastError = message
        feedbackFor(app.pendingPackageId, "Error: " + message)
        clearPending()
    }

    function acceptState(parsed) {
        app.pollFailures = 0
        var now = Date.now()
        if (typeof parsed.heartbeat_ts === "number" && parsed.heartbeat_ts > 0 &&
                parsed.heartbeat_ts !== app.lastHeartbeat) {
            app.lastHeartbeat = parsed.heartbeat_ts
            app.lastHeartbeatAt = now
        }
        app.daemonOnline = !!(parsed.daemon_alive && (app.lastHeartbeat <= 0 ||
                               (now >= app.lastHeartbeatAt && now - app.lastHeartbeatAt < 25000)))
        app.stateData = parsed
        var daemonBusy = !!(parsed.busy || parsed.busy_pkg)
        var result = parsed.last_request
        if (app.pendingRequestId !== "") {
            if (daemonBusy && !app.pendingAcked) {
                app.pendingAcked = true
                ackTimeout.stop()
                execTimeout.restart()
            }
            if (daemonBusy || !result || result.id !== app.pendingRequestId) return
            var donePkg = app.pendingPackageId
            var doneAct = app.pendingAction
            var doneRev = app.pendingSettingsRev
            clearPending()
            syncOpenSheets(doneAct === "set_config" && result.ok === true, donePkg, doneRev)
            if (result.ok === true) {
                if (doneAct === "source_add") app.addSourceOpen = false
                app.lastError = ""
                feedbackFor(donePkg, doneAct === "set_config" ? "Settings applied." : "Done.")
            } else {
                app.lastErrorReqId = result.id
                app.lastError = String(result.error || parsed.last_status || "Request failed.")
                if (doneAct === "source_add") addSourceSheet.errorMessage = app.lastError
                feedbackFor(donePkg, "Error: " + app.lastError)
            }
        } else {
            app.busyGlobal = daemonBusy
            if (daemonBusy) return
            syncOpenSheets(false, "", -1)
            if (result && result.ok === false && result.id !== app.lastErrorReqId) {
                app.lastErrorReqId = result.id
                app.lastError = String(result.error || parsed.last_status || "Request failed.")
            }
        }
    }

    function pollFailed() {
        if (++app.pollFailures >= 3) app.daemonOnline = false
    }

    function pollState() {
        var sequence = ++app.pollSequence
        var r = new XMLHttpRequest()
        r.onreadystatechange = function() {
            if (sequence !== app.pollSequence || r.readyState !== XMLHttpRequest.DONE) return
            var parsed
            try {
                if (r.status >= 400 || !r.responseText) return app.pollFailed()
                parsed = JSON.parse(r.responseText)
            } catch (e) {
                return app.pollFailed()
            }
            if (!parsed || typeof parsed.daemon_alive !== "boolean") return app.pollFailed()
            app.acceptState(parsed)
        }
        try {
            r.open("GET", "file:///tmp/nactopus/state.json")
            r.send()
        } catch (e) {
            app.pollFailed()
        }
    }

    function sendRequest(action, pkgId, values, settingsRev, extra) {
        if (!app.daemonOnline || app.busyGlobal || app.pendingRequestId !== "") return false
        var rid = "r-" + String(Date.now())
        var request = { id: rid, action: action, package: pkgId || "" }
        if (extra) {
            if (extra.source_id !== undefined) request.source_id = extra.source_id
            if (extra.url !== undefined) request.url = extra.url
            if (extra.name !== undefined) request.name = extra.name
        }
        if (action === "source_add") addSourceSheet.errorMessage = ""
        if (action === "set_config") request.values = values
        app.lastError = ""
        app.pendingRequestId = rid
        app.pendingPackageId = request.package
        app.pendingAction = action
        app.pendingSettingsRev = action === "set_config" ? settingsRev : -1
        app.pendingAcked = false
        app.busyGlobal = true
        ackTimeout.restart()
        var r = new XMLHttpRequest()
        r.onreadystatechange = function() {
            if (r.readyState !== XMLHttpRequest.DONE || app.pendingRequestId !== rid) return
            // Local file URLs can report status zero. The daemon confirms delivery.
            if (r.status && (r.status < 200 || r.status >= 300))
                app.failPending("Could not write request.")
            else quickPoll.restart()
        }
        try {
            r.open("PUT", "file:///tmp/nactopus/req")
            r.send(JSON.stringify(request) + "\n")
        } catch (e) {
            app.failPending("Could not write request.")
        }
        return app.pendingRequestId === rid
    }

    Component.onCompleted: pollState()

    // Unload cleanly after 2 minutes behind another NAC screen
    Timer { interval: 120000; running: !app.shown && !app.pendingRequestId; onTriggered: app.closeRequested() }
    Timer { interval: 2500; repeat: true; running: app.shown || app.pendingRequestId !== ""; onTriggered: app.pollState() }
    Timer { id: quickPoll; interval: 450; repeat: false; onTriggered: app.pollState() }
    Timer {
        id: ackTimeout
        interval: 15000
        onTriggered: if (!app.pendingAcked && !app.stateData.busy && !app.stateData.busy_pkg)
                         app.failPending("Daemon did not acknowledge request within 15s.")
    }
    Timer {
        id: execTimeout
        interval: 150000
        onTriggered: app.failPending("Request did not complete within 150s. Check status before retrying.")
    }

    // ==================== NATIVE NAC CHROME ====================
    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", Theme.colors.bgBase) }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }

    // Top NAC Header
    Item {
        id: header
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: Theme.ambiance(Style, "fcb_header_height", Theme.px(88, app.u))

        BackButton {
            id: backBtn
            width: ScreenInfo.dpiPx(80)
            height: parent.height
            onClicked: app.closeRequested()
            VerticalSeparator { anchors.right: parent.right; visible: !backBtn.pressed }
        }

        Image {
            id: headerLogo
            anchors { left: backBtn.right; leftMargin: Theme.px(18, app.u); verticalCenter: parent.verticalCenter }
            width: Theme.px(44, app.u)
            height: Theme.px(44, app.u)
            source: "assets/nactopus-logo.png"
            fillMode: Image.PreserveAspectFit
            smooth: true
        }

        Label {
            anchors { left: headerLogo.right; leftMargin: Theme.px(12, app.u); verticalCenter: parent.verticalCenter }
            text: "Nactopus"
            color: Theme.ambiance(Style, "global_header_font_color", Theme.colors.textPrimary)
            font.family: Theme.ambiance(Style, "global_header_font_family", Theme.typography.fontFamily)
            font.pixelSize: Theme.ambiance(Style, "global_header_font_size", Theme.px(Theme.typography.h2, app.u))
            font.weight: Font.Light
        }

        // Right status badges (Reboot indicator + Online/Offline pill)
        Row {
            anchors { right: parent.right; rightMargin: Theme.px(24, app.u); verticalCenter: parent.verticalCenter }
            spacing: Theme.px(12, app.u)

            Rectangle {
                visible: app.anyRebootNeeded()
                height: Theme.px(34, app.u)
                width: rbHdrLbl.implicitWidth + Theme.px(20, app.u)
                radius: Theme.px(17, app.u)
                color: Theme.colors.warningSoft
                border.width: 1
                border.color: Theme.colors.warning

                Label {
                    id: rbHdrLbl
                    anchors.centerIn: parent
                    text: "REBOOT REQUIRED"
                    color: Theme.colors.warning
                    font.pixelSize: Theme.px(Theme.typography.badge, app.u)
                    font.weight: Font.Bold
                }
            }

            Rectangle {
                height: Theme.px(34, app.u)
                width: netRow.implicitWidth + Theme.px(22, app.u)
                radius: Theme.px(17, app.u)
                color: app.isOnline ? Theme.colors.successSoft : Theme.colors.bgSurfaceElevated
                border.width: 1
                border.color: app.isOnline ? Theme.colors.success : Theme.colors.borderSubtle

                Row {
                    id: netRow
                    anchors.centerIn: parent
                    spacing: Theme.px(8, app.u)

                    Rectangle {
                        width: Theme.px(10, app.u)
                        height: Theme.px(10, app.u)
                        radius: width / 2
                        color: app.isOnline ? Theme.colors.success : Theme.colors.textMuted
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Label {
                        text: app.isOnline ? "ONLINE" : "OFFLINE"
                        color: app.isOnline ? Theme.colors.success : Theme.colors.textSecondary
                        font.pixelSize: Theme.px(Theme.typography.badge, app.u)
                        font.weight: Font.Bold
                    }
                }
            }
        }

        Rectangle {
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: Theme.ambiance(Style, "global_header_bottom_line_height", 2)
            color: Theme.ambiance(Style, "global_header_bottom_line_color", Theme.colors.borderSubtle)
        }
    }

    // ==================== MAIN BODY (SIDEBAR + CONTENT) ====================
    Item {
        id: bodyArea
        anchors { top: header.bottom; left: parent.left; right: parent.right; bottom: parent.bottom }

        // Left Sidebar (PS5 Payload Manager / Homebrew Store inspired)
        Rectangle {
            id: sidebar
            anchors { top: parent.top; bottom: parent.bottom; left: parent.left }
            width: Theme.px(Theme.spacing.sidebarWidth, app.u)
            color: Theme.colors.bgSidebar

            Rectangle {
                anchors { top: parent.top; bottom: parent.bottom; right: parent.right }
                width: 1
                color: Theme.colors.divider
            }

            Column {
                anchors { top: parent.top; topMargin: Theme.px(18, app.u); left: parent.left; right: parent.right; leftMargin: Theme.px(12, app.u); rightMargin: Theme.px(12, app.u) }
                spacing: Theme.px(10, app.u)

                Repeater {
                    model: [
                        { id: "store",    label: "Store",    badge: app.catalogList.length > 0 ? String(app.catalogList.length) : "" },
                        { id: "manage",   label: "Manage",   badge: app.installedList.length > 0 ? String(app.installedList.length) : "" },
                        { id: "sources", label: "Sources", badge: app.sourcesList.length > 0 ? String(app.sourcesList.length) : "" },
                        { id: "settings", label: "Settings", badge: "" }
                    ]

                    Rectangle {
                        property bool active: app.activeTab === modelData.id
                        width: parent.width
                        height: Theme.px(74, app.u)
                        radius: Theme.px(10, app.u)
                        color: active ? Theme.colors.accentSoft : (navMouse.pressed ? Theme.colors.bgSurfacePressed : "transparent")
                        border.width: active ? 1 : 0
                        border.color: Theme.colors.accent

                        // Active left accent indicator bar
                        Rectangle {
                            visible: active
                            anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                            width: Theme.px(4, app.u)
                            height: Theme.px(36, app.u)
                            radius: 2
                            color: Theme.colors.accent
                        }

                        Label {
                            anchors { left: parent.left; leftMargin: Theme.px(18, app.u); verticalCenter: parent.verticalCenter }
                            text: modelData.label
                            color: active ? Theme.colors.textPrimary : Theme.colors.textSecondary
                            font.pixelSize: Theme.px(Theme.typography.h3, app.u)
                            font.weight: active ? Font.DemiBold : Font.Normal
                        }

                        Rectangle {
                            visible: modelData.badge !== ""
                            anchors { right: parent.right; rightMargin: Theme.px(14, app.u); verticalCenter: parent.verticalCenter }
                            height: Theme.px(26, app.u)
                            width: Math.max(Theme.px(28, app.u), bLbl.implicitWidth + Theme.px(14, app.u))
                            radius: Theme.px(13, app.u)
                            color: active ? Theme.colors.accent : Theme.colors.bgSurfaceElevated

                            Label {
                                id: bLbl
                                anchors.centerIn: parent
                                text: modelData.badge
                                color: active ? Theme.colors.bgBase : Theme.colors.textSecondary
                                font.pixelSize: Theme.px(Theme.typography.badge, app.u)
                                font.weight: Font.Bold
                            }
                        }

                        MouseArea {
                            id: navMouse
                            anchors.fill: parent
                            onClicked: app.activeTab = modelData.id
                        }
                    }
                }
            }

            // Bottom device info footer in sidebar
            Column {
                anchors { bottom: parent.bottom; bottomMargin: Theme.px(16, app.u); left: parent.left; right: parent.right; leftMargin: Theme.px(16, app.u); rightMargin: Theme.px(16, app.u) }
                spacing: Theme.px(4, app.u)

                Label {
                    text: (app.stateData.device && app.stateData.device.wave) ? app.stateData.device.wave : "NAC Wave 3/4"
                    color: Theme.colors.textSecondary
                    font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                    font.weight: Font.DemiBold
                }
                Label {
                    width: parent.width
                    text: "v" + (app.stateData.nactopus_version || "0.1.0")
                    color: Theme.colors.textMuted
                    font.pixelSize: Theme.px(Theme.typography.badge, app.u)
                    elide: Text.ElideRight
                }
            }
        }

        // ==================== CONTENT PANE ====================
        Item {
            id: contentPane
            anchors { top: parent.top; bottom: parent.bottom; left: sidebar.right; right: parent.right }

            // Slim error banner when last_request failed
            Rectangle {
                id: errorBanner
                visible: app.lastError !== ""
                anchors { top: parent.top; left: parent.left; right: parent.right; leftMargin: Theme.px(20, app.u); rightMargin: Theme.px(20, app.u); topMargin: Theme.px(10, app.u) }
                height: visible ? Theme.px(44, app.u) : 0
                radius: Theme.px(8, app.u)
                color: Theme.colors.dangerSoft
                border.width: 1
                border.color: Theme.colors.danger
                z: 5

                Label {
                    anchors { left: parent.left; leftMargin: Theme.px(14, app.u); right: errDismiss.left; rightMargin: Theme.px(10, app.u); verticalCenter: parent.verticalCenter }
                    text: "Error: " + app.lastError
                    color: Theme.colors.danger
                    font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }

                Label {
                    id: errDismiss
                    anchors { right: parent.right; rightMargin: Theme.px(14, app.u); verticalCenter: parent.verticalCenter }
                    text: "\u2715"
                    color: Theme.colors.textSecondary
                    font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                    MouseArea {
                        anchors { fill: parent; margins: -Theme.px(10, app.u) }
                        onClicked: app.lastError = ""
                    }
                }
            }

            // Subtle daemon-down note: only shown when the daemon reports
            // itself gone, so normal operation stays uncluttered.
            Rectangle {
                id: daemonBanner
                visible: !app.daemonOnline
                anchors { top: errorBanner.visible ? errorBanner.bottom : parent.top; left: parent.left; right: parent.right; leftMargin: Theme.px(20, app.u); rightMargin: Theme.px(20, app.u); topMargin: Theme.px(10, app.u) }
                height: visible ? Theme.px(40, app.u) : 0
                radius: Theme.px(8, app.u)
                color: Theme.colors.warningSoft
                border.width: 1
                border.color: Theme.colors.warning
                z: 5

                Label {
                    anchors { left: parent.left; leftMargin: Theme.px(14, app.u); right: parent.right; rightMargin: Theme.px(14, app.u); verticalCenter: parent.verticalCenter }
                    text: "Daemon offline \u2014 showing last known state. Package actions are unavailable."
                    color: Theme.colors.warning
                    font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }
            }

            // -------------------- 1. STORE VIEW --------------------
            Item {
                visible: app.activeTab === "store"
                anchors {
                    top: daemonBanner.visible ? daemonBanner.bottom : (errorBanner.visible ? errorBanner.bottom : parent.top)
                    left: parent.left
                    right: parent.right
                    bottom: parent.bottom
                    margins: Theme.px(20, app.u)
                }

                // Offline banner
                Rectangle {
                    id: offlineBanner
                    visible: !app.isOnline
                    anchors { top: parent.top; left: parent.left; right: parent.right }
                    height: visible ? Theme.px(64, app.u) : 0
                    radius: Theme.px(10, app.u)
                    color: Theme.colors.warningSoft
                    border.width: 1
                    border.color: Theme.colors.warning

                    Label {
                        anchors { left: parent.left; leftMargin: Theme.px(18, app.u); right: retryBtn.left; rightMargin: Theme.px(12, app.u); verticalCenter: parent.verticalCenter }
                        text: "Offline \u2014 Connect Wi-Fi/Hotspot to browse Store"
                        color: Theme.colors.warning
                        font.pixelSize: Theme.px(Theme.typography.body, app.u)
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }

                    Rectangle {
                        id: retryBtn
                        anchors { right: parent.right; rightMargin: Theme.px(12, app.u); verticalCenter: parent.verticalCenter }
                        width: Theme.px(116, app.u)
                        height: Theme.px(44, app.u)
                        radius: Theme.px(8, app.u)
                        color: retryMouse.pressed ? Theme.colors.warning : Theme.colors.bgSurfaceElevated
                        border.width: 1
                        border.color: Theme.colors.warning

                        Label {
                            anchors.centerIn: parent
                            text: "Refresh"
                            color: Theme.colors.textPrimary
                            font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                            font.weight: Font.DemiBold
                        }
                        MouseArea {
                            id: retryMouse
                            anchors.fill: parent
                            enabled: app.daemonOnline && !app.busyGlobal
                            onClicked: app.sendRequest("sync", "")
                        }
                    }
                }

                // Category filter strip (matches PACKAGE_SPEC.md)
                Row {
                    id: scopeStrip
                    anchors {
                        top: offlineBanner.visible ? offlineBanner.bottom : parent.top
                        topMargin: offlineBanner.visible ? Theme.px(14, app.u) : 0
                        left: parent.left
                        right: parent.right
                    }
                    height: Theme.px(46, app.u)
                    spacing: Theme.px(10, app.u)

                    Repeater {
                        model: [
                            { key: "all", label: "All Sources" },
                            { key: "official", label: "Official" },
                            { key: "thirdparty", label: "3rd-Party" }
                        ]
                        Rectangle {
                            property bool isSel: app.selectedSourceScope === modelData.key
                            height: Theme.px(44, app.u)
                            width: scopeLabel.implicitWidth + Theme.px(28, app.u)
                            radius: Theme.px(8, app.u)
                            color: isSel ? Theme.colors.accentSoft : Theme.colors.bgSurface
                            border.width: 1
                            border.color: isSel ? Theme.colors.accent : Theme.colors.borderSubtle

                            Label {
                                id: scopeLabel
                                anchors.centerIn: parent
                                text: modelData.label
                                color: isSel ? Theme.colors.accent : Theme.colors.textSecondary
                                font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                                font.weight: isSel ? Font.Bold : Font.Normal
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: app.selectedSourceScope = modelData.key
                            }
                        }
                    }
                }

                // Store Catalog Grid
                Row {
                    id: catStrip
                    anchors {
                        top: scopeStrip.bottom
                        topMargin: Theme.px(8, app.u)
                        left: parent.left
                        right: parent.right
                    }
                    height: Theme.px(46, app.u)
                    spacing: Theme.px(10, app.u)

                    Repeater {
                        model: [
                            { key: "All",       label: "All" },
                            { key: "app",       label: "Apps" },
                            { key: "interface", label: "Interface" },
                            { key: "audio",     label: "Audio" },
                            { key: "camera",    label: "Camera" },
                            { key: "utility",   label: "Utility" }
                        ]
                        Rectangle {
                            property bool isSel: app.selectedCategory === modelData.key
                            height: Theme.px(44, app.u)
                            width: catPillLbl.implicitWidth + Theme.px(28, app.u)
                            radius: Theme.px(22, app.u)
                            color: isSel ? Theme.colors.accent : Theme.colors.bgSurface
                            border.width: 1
                            border.color: isSel ? Theme.colors.accent : Theme.colors.borderSubtle

                            Label {
                                id: catPillLbl
                                anchors.centerIn: parent
                                text: modelData.label
                                color: isSel ? Theme.colors.bgBase : Theme.colors.textSecondary
                                font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                                font.weight: isSel ? Font.Bold : Font.Normal
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: app.selectedCategory = modelData.key
                            }
                        }
                    }
                }

                // Store Catalog Grid
                Quick.GridView {
                    id: storeGrid
                    anchors {
                        top: catStrip.bottom
                        topMargin: Theme.px(16, app.u)
                        left: parent.left
                        right: parent.right
                        bottom: parent.bottom
                    }
                    clip: true
                    boundsBehavior: Quick.Flickable.StopAtBounds
                    cellWidth: Math.floor(width / 2)
                    cellHeight: Theme.px(Theme.spacing.cardHeight + 14, app.u)
                    model: app.filteredCatalog()

                    delegate: Item {
                        width: storeGrid.cellWidth
                        height: storeGrid.cellHeight

                        PackageCard {
                            anchors { fill: parent; rightMargin: Theme.px(14, app.u); bottomMargin: Theme.px(14, app.u) }
                            u: app.u
                            mode: "store"
                            pkg: modelData
                            busy: app.busyGlobal
                            daemonOnline: app.daemonOnline
                            onClicked: app.selectedPkg = pkg
                        }
                    }
                }

                // Empty store state
                Label {
                    visible: app.filteredCatalog().length === 0
                    anchors.centerIn: storeGrid
                    text: app.isOnline ? "No packages found in this category." : "Connect to Wi-Fi or Hotspot to load the Nactopus catalog."
                    color: Theme.colors.textSecondary
                    font.pixelSize: Theme.px(Theme.typography.body, app.u)
                }
            }

            // -------------------- 2. MANAGE VIEW (OFFLINE-READY) --------------------
            Item {
                visible: app.activeTab === "manage"
                anchors {
                    top: daemonBanner.visible ? daemonBanner.bottom : (errorBanner.visible ? errorBanner.bottom : parent.top)
                    left: parent.left
                    right: parent.right
                    bottom: parent.bottom
                    margins: Theme.px(20, app.u)
                }

                // Warning banner when rescue disabled tweaks after failed boots
                Rectangle {
                    id: rescueBanner
                    visible: app.tweaksDisabled
                    anchors { top: parent.top; left: parent.left; right: parent.right }
                    height: visible ? Theme.px(56, app.u) : 0
                    radius: Theme.px(10, app.u)
                    color: Theme.colors.warningSoft
                    border.width: 1
                    border.color: Theme.colors.warning

                    Label {
                        anchors { fill: parent; leftMargin: Theme.px(16, app.u); rightMargin: Theme.px(16, app.u) }
                        verticalAlignment: Text.AlignVCenter
                        text: "Safe mode active \u2014 Rescue temporarily disabled tweaks after a boot issue."
                        color: Theme.colors.warning
                        font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }
                }

                Quick.ListView {
                    id: manageList
                    anchors {
                        top: rescueBanner.visible ? rescueBanner.bottom : parent.top
                        topMargin: rescueBanner.visible ? Theme.px(12, app.u) : 0
                        left: parent.left
                        right: parent.right
                        bottom: parent.bottom
                    }
                    clip: true
                    spacing: Theme.px(12, app.u)
                    boundsBehavior: Quick.Flickable.StopAtBounds
                    model: app.installedList

                    delegate: PackageCard {
                        width: manageList.width
                        height: Theme.px(108, app.u)
                        u: app.u
                        mode: "manage"
                        pkg: modelData
                        busy: app.busyGlobal
                        daemonOnline: app.daemonOnline
                        onClicked: app.selectedPkg = pkg
                        onToggleEnabled: app.sendRequest(enabled ? "enable" : "disable", pkgId)
                        onConfigureRequested: app.configuringPkg = app.findInstalledById(pkg.id)
                        onRemoveRequested: app.sendRequest("uninstall", pkg.id)
                    }
                }

                Label {
                    visible: app.installedList.length === 0
                    anchors.centerIn: parent
                    text: "No tweaks or apps installed yet. Browse the Store to get started."
                    color: Theme.colors.textSecondary
                    font.pixelSize: Theme.px(Theme.typography.body, app.u)
                }
            }

            // Sources
            Item {
                visible: app.activeTab === "sources"
                anchors {
                    top: daemonBanner.visible ? daemonBanner.bottom : (errorBanner.visible ? errorBanner.bottom : parent.top)
                    bottom: parent.bottom
                    left: parent.left
                    right: parent.right
                    margins: Theme.px(20, app.u)
                }
                readonly property bool canEdit: app.daemonOnline && !app.busyGlobal

                Row {
                    id: sourceBar
                    anchors.right: parent.right
                    spacing: Theme.px(12, app.u)
                    enabled: parent.canEdit
                    opacity: enabled ? 1 : 0.5
                    Repeater {
                        model: ["Refresh All", "+ Add Source"]
                        Rectangle {
                            width: Theme.px(164, app.u)
                            height: Theme.px(58, app.u)
                            radius: Theme.px(8, app.u)
                            color: index === 1 ? Theme.colors.accent : Theme.colors.bgSurfaceElevated
                            opacity: sourceAction.pressed ? 0.7 : 1
                            Label {
                                anchors.centerIn: parent
                                text: modelData
                                font.pixelSize: Theme.px(18, app.u)
                                font.bold: true
                                color: index === 1 ? Theme.colors.bgBase : Theme.colors.textPrimary
                            }
                            MouseArea {
                                id: sourceAction
                                anchors.fill: parent
                                onClicked: {
                                    if (index === 0) app.sendRequest("sync", "")
                                    else app.addSourceOpen = true
                                }
                            }
                        }
                    }
                }
                Label {
                    anchors { left: parent.left; right: sourceBar.left; verticalCenter: sourceBar.verticalCenter }
                    text: app.sourcesList.length + " repo source(s)"
                    color: Theme.colors.textPrimary
                    font.pixelSize: Theme.px(24, app.u)
                    elide: Text.ElideRight
                }
                Label {
                    id: sourceHint
                    anchors.bottom: parent.bottom
                    width: parent.width
                    textFormat: Text.PlainText
                    text: "Tip: You can also add repos from PC via tools/deploy.py source add <url>"
                    font.pixelSize: Theme.px(16, app.u)
                    color: Theme.colors.textSecondary
                    wrapMode: Text.Wrap
                }
                Quick.ListView {
                    id: repoList
                    anchors { top: sourceBar.bottom; bottom: sourceHint.top; topMargin: spacing; bottomMargin: spacing }
                    width: parent.width
                    spacing: Theme.px(12, app.u)
                    clip: true
                    boundsBehavior: Quick.Flickable.StopAtBounds
                    model: app.sourcesList
                    delegate: Rectangle {
                        id: repoRow
                        width: repoList.width
                        height: Theme.px(112, app.u)
                        radius: Theme.px(10, app.u)
                        color: Theme.colors.bgSurface
                        property var repo: modelData
                        property string syncState: repo.status || "never"
                        property color tone: syncState === "synced" ? Theme.colors.success :
                                             syncState === "stale" ? Theme.colors.warning :
                                             syncState === "error" ? Theme.colors.danger : Theme.colors.textSecondary
                        Row {
                            id: repoControls
                            anchors { right: parent.right; rightMargin: Theme.px(16, app.u); verticalCenter: parent.verticalCenter }
                            spacing: Theme.px(12, app.u)
                            enabled: repoList.parent.canEdit
                            opacity: enabled ? 1 : 0.5
                            ToggleSwitch {
                                anchors.verticalCenter: parent.verticalCenter
                                checkable: false
                                checked: !!repoRow.repo.enabled
                                onClicked: app.sendRequest(repoRow.repo.enabled ? "source_disable" : "source_enable", "", undefined, -1, { source_id: repoRow.repo.id })
                            }
                            Rectangle {
                                visible: modelData.official !== true
                                anchors.verticalCenter: parent.verticalCenter
                                width: Theme.px(112, app.u)
                                height: Theme.px(58, app.u)
                                radius: Theme.px(8, app.u)
                                color: removeTap.pressed ? Theme.colors.bgSurfacePressed : Theme.colors.dangerSoft
                                Label {
                                    anchors.centerIn: parent
                                    text: "Remove"
                                    color: Theme.colors.danger
                                    font.pixelSize: Theme.px(18, app.u)
                                }
                                MouseArea {
                                    id: removeTap
                                    anchors.fill: parent
                                    onClicked: app.sendRequest("source_remove", "", undefined, -1, { source_id: repoRow.repo.id })
                                }
                            }
                        }
                        Column {
                            anchors { left: parent.left; right: repoControls.left; margins: Theme.px(16, app.u); verticalCenter: parent.verticalCenter }
                            spacing: Theme.px(6, app.u)
                            Row {
                                width: parent.width
                                spacing: Theme.px(8, app.u)
                                Label {
                                    width: Math.max(0, Math.min(implicitWidth, parent.width - Theme.px(320, app.u)))
                                    text: repoRow.repo.name || repoRow.repo.id
                                    textFormat: Text.PlainText
                                    font.pixelSize: Theme.px(22, app.u)
                                    font.bold: true
                                    color: Theme.colors.textPrimary
                                    elide: Text.ElideRight
                                }
                                Repeater {
                                    model: 2
                                    Rectangle {
                                        height: Theme.px(28, app.u)
                                        width: repoBadge.implicitWidth + Theme.px(16, app.u)
                                        radius: Theme.px(6, app.u)
                                        color: index ? Theme.colors.bgSurfaceElevated : ((repoRow.repo.official || repoRow.repo.verified) ? Theme.colors.successSoft : Theme.colors.warningSoft)
                                        Label {
                                            id: repoBadge
                                            anchors.centerIn: parent
                                            text: index ? repoRow.syncState.toUpperCase() : ((repoRow.repo.official || repoRow.repo.verified) ? "VERIFIED OFFICIAL" : "3RD-PARTY")
                                            color: index ? repoRow.tone : ((repoRow.repo.official || repoRow.repo.verified) ? Theme.colors.success : Theme.colors.warning)
                                            font.pixelSize: Theme.px(15, app.u)
                                            font.bold: true
                                        }
                                    }
                                }
                            }
                            Label {
                                width: parent.width
                                text: repoRow.repo.url || ""
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                color: Theme.colors.textSecondary
                                font.pixelSize: Theme.px(17, app.u)
                            }
                            Label {
                                width: parent.width
                                text: (repoRow.repo.package_count || 0) + " package(s)" + (repoRow.repo.error ? "  ·  " + repoRow.repo.error : "")
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                color: repoRow.repo.error ? Theme.colors.danger : Theme.colors.textSecondary
                                font.pixelSize: Theme.px(17, app.u)
                            }
                        }
                    }
                }
            }

            // -------------------- 4. SETTINGS VIEW --------------------
            Quick.Flickable {
                visible: app.activeTab === "settings"
                anchors { top: daemonBanner.visible ? daemonBanner.bottom : (errorBanner.visible ? errorBanner.bottom : parent.top); bottom: parent.bottom; left: parent.left; right: parent.right; margins: Theme.px(24, app.u) }
                contentWidth: width
                contentHeight: settingsCol.implicitHeight
                clip: true
                boundsBehavior: Quick.Flickable.StopAtBounds

                Column {
                    id: settingsCol
                    width: parent.width
                    spacing: Theme.px(16, app.u)

                    // Repository & Updates card
                    Rectangle {
                        width: parent.width
                        height: Theme.px(148, app.u)
                        radius: Theme.px(10, app.u)
                        color: Theme.colors.bgSurface
                        border.width: 1
                        border.color: Theme.colors.borderSubtle

                        Column {
                            anchors { left: parent.left; right: checkUpdBtn.left; margins: Theme.px(20, app.u); verticalCenter: parent.verticalCenter }
                            spacing: Theme.px(6, app.u)

                            Label {
                                text: "Repository & Updates"
                                color: Theme.colors.textPrimary
                                font.pixelSize: Theme.px(Theme.typography.h3, app.u)
                                font.weight: Font.DemiBold
                            }
                            Label {
                                width: parent.width
                                text: "Repo URL: " + (app.stateData.repo_url || "https://repo.nactopus.org/index.json")
                                color: Theme.colors.textSecondary
                                font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                                elide: Text.ElideRight
                            }
                            Label {
                                text: app.stateData.last_status || (app.isOnline ? "Ready to sync catalog and check updates." : "Offline \u2014 connect Wi-Fi/Hotspot to check updates.")
                                color: Theme.colors.accent
                                font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                            }
                        }

                        Rectangle {
                            id: checkUpdBtn
                            anchors { right: parent.right; rightMargin: Theme.px(20, app.u); verticalCenter: parent.verticalCenter }
                            width: Theme.px(200, app.u)
                            height: Theme.px(60, app.u)
                            radius: Theme.px(Theme.spacing.buttonRadius, app.u)
                            color: updMouse.pressed ? Theme.colors.accentPressed : Theme.colors.accent

                            Label {
                                anchors.centerIn: parent
                                text: "Check for Updates"
                                color: Theme.colors.bgBase
                                font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                                font.weight: Font.Bold
                            }
                            MouseArea {
                                id: updMouse
                                anchors.fill: parent
                                enabled: app.daemonOnline && !app.busyGlobal
                                onClicked: app.sendRequest("sync", "")
                            }
                        }
                    }

                    // Rescue & Backup Status card
                    Rectangle {
                        width: parent.width
                        height: Theme.px(136, app.u)
                        radius: Theme.px(10, app.u)
                        color: Theme.colors.bgSurface
                        border.width: 1
                        border.color: Theme.colors.borderSubtle

                        Column {
                            anchors { left: parent.left; right: backupBtn.left; margins: Theme.px(20, app.u); verticalCenter: parent.verticalCenter }
                            spacing: Theme.px(6, app.u)

                            Row {
                                spacing: Theme.px(10, app.u)
                                Label {
                                    text: "Rescue & Backup"
                                    color: Theme.colors.textPrimary
                                    font.pixelSize: Theme.px(Theme.typography.h3, app.u)
                                    font.weight: Font.DemiBold
                                }
                                Rectangle {
                                    height: Theme.px(26, app.u)
                                    width: rStatLbl.implicitWidth + Theme.px(16, app.u)
                                    radius: Theme.px(6, app.u)
                                    color: app.backupReady ? Theme.colors.successSoft : Theme.colors.warningSoft
                                    anchors.verticalCenter: parent.verticalCenter

                                    Label {
                                        id: rStatLbl
                                        anchors.centerIn: parent
                                        text: app.backupReady ? "BACKUP READY" : "NO BACKUP"
                                        color: app.backupReady ? Theme.colors.success : Theme.colors.warning
                                        font.pixelSize: Theme.px(Theme.typography.badge, app.u)
                                        font.weight: Font.Bold
                                    }
                                }
                            }

                            Label {
                                text: (app.stateData.rescue && app.stateData.rescue.available ? "Rescue: Active" : "Rescue: Inactive") + "   Last Snapshot: " + ((app.stateData.rescue && app.stateData.rescue.last_backup) ? app.stateData.rescue.last_backup : "Never")
                                color: Theme.colors.textSecondary
                                font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                            }
                        }

                        Rectangle {
                            id: backupBtn
                            anchors { right: parent.right; rightMargin: Theme.px(20, app.u); verticalCenter: parent.verticalCenter }
                            width: Theme.px(180, app.u)
                            height: Theme.px(60, app.u)
                            radius: Theme.px(Theme.spacing.buttonRadius, app.u)
                            color: bkMouse.pressed ? Theme.colors.bgSurfacePressed : Theme.colors.bgSurfaceElevated
                            border.width: 1
                            border.color: Theme.colors.borderStrong

                            Label {
                                anchors.centerIn: parent
                                text: "Create Backup"
                                color: Theme.colors.textPrimary
                                font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                                font.weight: Font.DemiBold
                            }
                            MouseArea {
                                id: bkMouse
                                anchors.fill: parent
                                enabled: app.daemonOnline && !app.busyGlobal
                                onClicked: app.sendRequest("create_backup", "")
                            }
                        }
                    }

                    // About Nactopus card
                    Rectangle {
                        width: parent.width
                        height: Theme.px(124, app.u)
                        radius: Theme.px(10, app.u)
                        color: Theme.colors.bgSurface
                        border.width: 1
                        border.color: Theme.colors.borderSubtle

                        Row {
                            anchors { fill: parent; margins: Theme.px(20, app.u) }
                            spacing: Theme.px(18, app.u)

                            Image {
                                width: Theme.px(72, app.u)
                                height: Theme.px(72, app.u)
                                source: "assets/nactopus-logo.png"
                                fillMode: Image.PreserveAspectFit
                                anchors.verticalCenter: parent.verticalCenter
                                smooth: true
                            }

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: Theme.px(4, app.u)

                                Label {
                                    text: "Nactopus v" + (app.stateData.nactopus_version || "0.1.0")
                                    color: Theme.colors.textPrimary
                                    font.pixelSize: Theme.px(Theme.typography.h3, app.u)
                                    font.weight: Font.DemiBold
                                }
                                Label {
                                    text: "Native Homebrew Store & Tweak Manager for PSA NAC Wave 3/4"
                                    color: Theme.colors.textSecondary
                                    font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                                }
                                Label {
                                    text: "Firmware: " + ((app.stateData.device && app.stateData.device.firmware) ? app.stateData.device.firmware : "Unknown")
                                    color: Theme.colors.textMuted
                                    font.pixelSize: Theme.px(Theme.typography.badge, app.u)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // ==================== OVERLAYS ====================
    AddSourceSheet {
        id: addSourceSheet
        open: app.addSourceOpen
        busy: app.busyGlobal
        daemonOnline: app.daemonOnline
        u: app.u
        onCloseRequested: app.addSourceOpen = false
        onSubmitRequested: app.sendRequest("source_add", "", undefined, -1, { url: url })
    }

    PackageDetailSheet {
        id: detailSheet
        pkg: app.selectedPkg
        deviceInfo: app.stateData.device || ({})
        installedList: app.installedList
        daemonOnline: app.daemonOnline
        installedIds: app.installedIdList()
        busy: app.busyGlobal
        u: app.u
        onCloseRequested: app.selectedPkg = null
        onInstallRequested: app.sendRequest("install", pkg.id, undefined, -1, { source_id: pkg.source_id || "" })
        onUpdateRequested: app.sendRequest("update", pkg.id)
        onRemoveRequested: app.sendRequest("uninstall", pkg.id)
        onConfigureRequested: {
            var target = app.findInstalledById(pkg.id)
            app.selectedPkg = null
            app.configuringPkg = target
        }
    }

    DynamicSettingsView {
        id: settingsView
        pkg: app.configuringPkg
        daemonOnline: app.daemonOnline
        busy: app.busyGlobal || !app.daemonOnline
        u: app.u
        onBackRequested: app.configuringPkg = null
        onSaveRequested: {
            if (app.sendRequest("set_config", pkgId, values, revision))
                settingsView.feedback = "Applying settings..."
        }
    }
}
