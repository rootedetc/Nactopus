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
    property bool embedded: false

    readonly property real u: height / 719
    property string activeTab: "store"        // "store" | "manage" | "sources" | "settings"
    property bool addSourceOpen: false
    property string selectedSourceScope: "all"
    readonly property var sourcesList: (stateData && stateData.sources) ? stateData.sources : []
    property string selectedCategory: "All"   // "All" | "app" | "interface" | "audio" | "camera" | "utility"
    property string searchQuery: ""
    property bool searchSheetOpen: false
    property bool compatibleOnly: false
    property bool localPromptDismissed: false
    property string pendingQuickId: ""
    property int quickSeq: 0
    property var requestedIcons: ({})
    property bool wasOnline: false
    property var filteredCatalogModel: []
    property string lastCatalogSig: ""

    onActiveTabChanged: items.positionViewAtBeginning()
    onSelectedSourceScopeChanged: refreshCatalogModel()
    onSelectedCategoryChanged: refreshCatalogModel()
    onCompatibleOnlyChanged: refreshCatalogModel()
    onSearchQueryChanged: refreshCatalogModel()

    // Daemon state loaded from /tmp/nactopus/state.json
    property var stateData: ({
        online: false,
        daemon_alive: false,
        heartbeat_ts: 0,
        nactopus_version: "0.2.0",
        nand_minimal: true,
        last_ack_id: "",
        repo_url: "https://repo.nactopus.org/index.json",
        device: { wave: "Wave 4", firmware: "Unknown", hardware: [] },
        rescue: { backup_available: false, available: false, boot_count: 0, overlay_disabled: false, tweaks_disabled: false, last_backup: "Disabled (minimal NAND)", partition_ok: true },
        sources: [],
        catalog: [],
        installed: [],
        active_job: null,
        queue: [],
        self_update: { current_version: "0.2.0", available: false, version: "", changelog: "", requires_reboot: false, checked: false, applied_version: "", error: "" },
        update_prompt: { pending: false, dismissed: false, checked_this_boot: false, self_update: { available: false, version: "", changelog: "" }, package_updates: [], total_count: 0 },
        media_cache: ({}),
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
    property string lastError: ""
    property string toastMessage: ""

    readonly property bool isOnline: !!(stateData && stateData.online)
    readonly property bool tweaksDisabled: !!(stateData && stateData.rescue && stateData.rescue.tweaks_disabled)
    readonly property var catalogList: (stateData && stateData.catalog) ? stateData.catalog : []
    readonly property var installedList: (stateData && stateData.installed) ? stateData.installed : []
    readonly property var mediaCacheMap: (stateData && stateData.media_cache) ? stateData.media_cache : ({})
    readonly property var activeJobInfo: (stateData && stateData.active_job) ? stateData.active_job : null
    readonly property var queueList: (stateData && stateData.queue) ? stateData.queue : []
    readonly property var selfUpdateInfo: (stateData && stateData.self_update) ? stateData.self_update : ({})
    readonly property bool promptShouldOpen: !!(stateData && stateData.update_prompt && stateData.update_prompt.pending && !stateData.update_prompt.dismissed && !localPromptDismissed)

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
        var scope = app.selectedSourceScope || "all"
        var cat = (app.selectedCategory || "All").toLowerCase()
        var query = String(app.searchQuery || "").replace(/^\s+|\s+$/g, "").toLowerCase()
        var onlyCompat = !!app.compatibleOnly
        var ranked = []
        for (var i = 0; i < app.catalogList.length; i++) {
            var item = app.catalogList[i]
            if (!item) continue
            if (scope === "official" && item.official !== true) continue
            if (scope === "thirdparty" && item.official !== false) continue
            if (cat !== "all" && String(item.category || "").toLowerCase() !== cat) continue
            var compat = isPackageCompatible(item)
            if (onlyCompat && !compat) continue
            if (query !== "") {
                var hay = [item.name || "", item.id || "", item.summary || "", item.description || "", item.author || ""].join(" ").toLowerCase()
                if (hay.indexOf(query) < 0) continue
            }
            var rank = 3
            if (item.update_available === true) rank = 0
            else if (compat && !item.installed && item.example !== true) rank = 1
            else if (item.installed) rank = 2
            ranked.push({ item: item, rank: rank, idx: i })
        }
        ranked.sort(function(a, b) {
            if (a.rank !== b.rank) return a.rank - b.rank
            return a.idx - b.idx
        })
        var out = []
        for (var j = 0; j < ranked.length; j++) out.push(ranked[j].item)
        return out
    }

    function isPackageCompatible(pkg) {
        if (!pkg) return false
        if (pkg.quarantined === true) return false
        if (pkg.example === true) return false
        if (pkg.compatible === false) return false
        if (pkg.compatibility && pkg.compatibility.compatible === false) return false
        var dev = (app.stateData && app.stateData.device) ? app.stateData.device : {}
        if (pkg.firmware && pkg.firmware.length > 0 && dev.firmware && dev.firmware !== "Unknown") {
            if (pkg.firmware.indexOf(dev.firmware) < 0) return false
        }
        if (pkg.hardware && pkg.hardware.length > 0) {
            var devHw = dev.hardware || []
            if (devHw.length > 0) {
                var matched = false
                for (var i = 0; i < pkg.hardware.length; i++) {
                    if (devHw.indexOf(pkg.hardware[i]) >= 0) { matched = true; break }
                }
                if (!matched) return false
            }
        }
        return true
    }

    function updateCount() {
        var count = 0
        var list = app.installedList || []
        for (var i = 0; i < list.length; i++) {
            if (list[i] && list[i].update_available === true) count++
        }
        if (app.stateData && app.stateData.self_update && app.stateData.self_update.available === true)
            count++
        return count
    }

    function jobForPackage(pkgId) {
        if (!pkgId) return { state: "", percent: 0, phase: "", id: "" }
        var activeJob = app.stateData ? app.stateData.active_job : null
        if (activeJob && activeJob.package === pkgId) {
            return {
                state: "active",
                percent: typeof activeJob.percent === "number" ? activeJob.percent : 0,
                phase: activeJob.phase || "",
                id: activeJob.id || ""
            }
        }
        var q = (app.stateData && app.stateData.queue) ? app.stateData.queue : []
        for (var i = 0; i < q.length; i++) {
            if (q[i] && q[i].package === pkgId) {
                return { state: "queued", percent: 0, phase: "queued", id: q[i].id || "" }
            }
        }
        return { state: "", percent: 0, phase: "", id: "" }
    }

    function jobActionLabel(job) {
        if (!job) return ""
        var act = String(job.action || "")
        if (act === "self_update") return "Updating Nactopus Store"
        var target = job.package || ""
        for (var i = 0; i < app.catalogList.length; i++) {
            if (app.catalogList[i].id === target && app.catalogList[i].name) { target = app.catalogList[i].name; break }
        }
        if (act === "install") return "Installing " + target
        if (act === "update") return "Updating " + target
        if (act === "uninstall") return "Removing " + target
        return target !== "" ? ("Working on " + target) : "Working..."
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
        app.busyGlobal = !!(app.stateData && (app.stateData.busy || app.stateData.busy_pkg))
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

    function refreshCatalogModel() {
        var next = app.filteredCatalog()
        var parts = []
        for (var i = 0; i < next.length; i++) {
            var p = next[i]
            parts.push(String(p.id || "") + "|" + String(p.source_id || "") + "|" + String(p.version || "") + "|" +
                       (p.installed ? "1" : "0") + (p.update_available ? "1" : "0") + (p.quarantined ? "1" : "0") +
                       (p.compatible === false ? "0" : "1") + (p.enabled ? "1" : "0") + "|" + String(p.icon || ""))
        }
        var sig = parts.join(";")
        if (sig !== app.lastCatalogSig) {
            app.lastCatalogSig = sig
            app.filteredCatalogModel = next
        }
    }

    function fetchMissingIcons() {
        var online = app.isOnline !== undefined ? app.isOnline : !!(app.stateData && app.stateData.online)
        if (!app.daemonOnline || !online || app.pendingQuickId !== "") return
        var cache = (app.stateData && app.stateData.media_cache) ? app.stateData.media_cache : {}
        if (!app.requestedIcons) app.requestedIcons = {}
        var batch = []
        var list = app.catalogList || []
        for (var i = 0; i < list.length && batch.length < 4; i++) {
            var url = list[i] ? list[i].icon_url : ""
            if (url && String(url).indexOf("https://") === 0 && !cache[url] && !app.requestedIcons[url]) {
                app.requestedIcons[url] = true
                batch.push(String(url))
            }
        }
        if (batch.length > 0) {
            app.sendQuickAction("fetch_media", { package: "", urls: batch })
        }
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
        if (parsed.online === true && !app.wasOnline) {
            app.requestedIcons = {}
        }
        app.wasOnline = !!parsed.online
        app.stateData = parsed
        app.refreshCatalogModel()
        if (app.pendingQuickId && parsed.last_ack_id === app.pendingQuickId) {
            app.pendingQuickId = ""
        }
        if (!parsed.update_prompt || !parsed.update_prompt.pending) {
            app.localPromptDismissed = false
        }
        var daemonBusy = !!(parsed.busy || parsed.busy_pkg)
        var result = parsed.last_request
        if (app.pendingRequestId !== "") {
            if ((daemonBusy || parsed.last_ack_id === app.pendingRequestId) && !app.pendingAcked) {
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
            if (!daemonBusy) {
                syncOpenSheets(false, "", -1)
                if (result && result.ok === false && result.id !== app.lastErrorReqId) {
                    app.lastErrorReqId = result.id
                    app.lastError = String(result.error || parsed.last_status || "Request failed.")
                }
            }
        }
        if (app.daemonOnline && app.shown !== false) {
            app.fetchMissingIcons()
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

    function sendQuickAction(action, payload) {
        if (!app.daemonOnline) return false
        app.quickSeq = (app.quickSeq || 0) + 1
        var rid = "q-" + String(Date.now()) + "-" + String(app.quickSeq)
        var request = { id: rid, action: action }
        if (payload) {
            for (var k in payload) {
                if (payload.hasOwnProperty(k)) request[k] = payload[k]
            }
        }
        app.pendingQuickId = rid
        var r = new XMLHttpRequest()
        r.onreadystatechange = function() {
            if (r.readyState !== XMLHttpRequest.DONE) return
            if (r.status && (r.status < 200 || r.status >= 300)) {
                if (app.pendingQuickId === rid) app.pendingQuickId = ""
                app.lastError = "Could not send request."
            } else {
                quickPoll.restart()
            }
        }
        try {
            r.open("PUT", "file:///tmp/nactopus/req")
            r.send(JSON.stringify(request) + "\n")
        } catch (e) {
            if (app.pendingQuickId === rid) app.pendingQuickId = ""
            app.lastError = "Could not send request."
            return false
        }
        return true
    }

    function enqueueJob(jobAction, pkgId, sourceId) {
        return app.sendQuickAction("enqueue", {
            job_action: jobAction,
            package: pkgId || "",
            source_id: sourceId || ""
        })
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

    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", "#000000") }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }            // touches do not reach the page below

    readonly property var tabs: ["store", "manage", "sources", "settings"]
    readonly property var categories: ["All", "App", "Interface", "Audio", "Camera", "Utility"]
    readonly property bool canEdit: daemonOnline && !busyGlobal
    readonly property var rescueInfo: stateData.rescue || ({})
    readonly property var device: stateData.device || ({})
    readonly property var officialSource: {
        for (var i = 0; i < sourcesList.length; i++)
            if (sourcesList[i].official) return sourcesList[i]
        return ({})
    }

    Item {
        id: header
        width: parent.width
        height: Theme.ambiance(Style, "fcb_header_height", Theme.px(88, app.u))
        BackButton {
            id: back
            visible: !app.embedded
            width: ScreenInfo.dpiPx(80); height: parent.height
            onClicked: app.closeRequested()
            VerticalSeparator { anchors.right: parent.right; visible: !back.pressed }
        }
        NacChoice {
            x: back.visible ? back.width : 0
            height: parent.height
            wide: (headerActions.x - x) / 4
            u: app.u
            names: ["Store", "Installed", "Sources", "Settings"]
            chosen: app.tabs.indexOf(app.activeTab)
            onPicked: app.activeTab = app.tabs[number]
        }
        Row {
            id: headerActions
            anchors.right: parent.right
            height: parent.height
            NacText {
                anchors.verticalCenter: parent.verticalCenter
                visible: text !== ""
                size: 22 * u
                color: Theme.ambiance(Style, "color_orange", "#F59E0B")
                text: !app.daemonOnline || !app.isOnline ? "OFFLINE" : app.anyRebootNeeded() ? "REBOOT REQUIRED" : ""
            }
            LabelButton {
                property int updates: app.updateCount()
                visible: updates > 0 || app.activeTab === "store" || app.activeTab === "sources"
                width: updates ? 280 * u : 200 * u; height: parent.height
                enabled: app.canEdit
                text: updates ? "Update All (" + updates + ")" : "Refresh"
                onClicked: if (updates) app.sendQuickAction("update_all", { include_self: true }); else app.sendRequest("sync", "")
            }
        }
        Rectangle {
            anchors.bottom: parent.bottom
            width: parent.width
            height: Theme.ambiance(Style, "global_header_bottom_line_height", 2)
            color: Theme.ambiance(Style, "global_header_bottom_line_color", "#2EA8E6")
        }
    }

    Item {
        id: statusBar
        anchors.top: header.bottom
        width: parent.width
        visible: !!app.activeJobInfo || app.queueList.length > 0 || app.lastError !== "" || !app.daemonOnline
        height: visible ? 64 * u : 0
        NacText {
            anchors { left: parent.left; leftMargin: 24 * u; right: clearButton.left; verticalCenter: parent.verticalCenter }
            color: app.lastError || !app.daemonOnline ? Theme.ambiance(Style, "color_orange", "#F59E0B") : Theme.ambiance(Style, "color_info", "#A8B5C2")
            text: app.lastError || (!app.daemonOnline ? "Waiting for Nactopus daemon" :
                  (app.activeJobInfo ? app.jobActionLabel(app.activeJobInfo) + "  " + (app.activeJobInfo.percent || 0) + "%  " +
                   (app.activeJobInfo.detail || app.activeJobInfo.phase || "") : "") +
                  (app.queueList.length ? "  ·  Queued " + app.queueList.length : ""))
        }
        LabelButton {
            id: clearButton
            anchors.right: parent.right
            visible: !!app.lastError || app.queueList.length > 0
            width: visible ? 200 * u : 0; height: parent.height
            text: app.lastError ? "Dismiss" : "Clear"
            onClicked: if (app.lastError) app.lastError = ""; else app.sendQuickAction("queue_cancel", { package: "", job_id: "" })
        }
        Rectangle {
            anchors.bottom: parent.bottom
            height: 3 * u
            width: parent.width * (app.activeJobInfo ? Math.min(100, Math.max(0, app.activeJobInfo.percent || 0)) / 100 : 0)
            color: Theme.ambiance(Style, "color_1", "#2EA8E6")
        }
        Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: Theme.ambiance(Style, "color_3", "#334155") }
    }

    Item {
        id: tools
        anchors.top: statusBar.bottom
        width: parent.width
        height: app.activeTab === "settings" ? 0 : app.activeTab === "manage" ? (app.tweaksDisabled ? 52 * u : 0) : 76 * u
        Row {
            visible: app.activeTab === "store"
            anchors.fill: parent
            NacChoice {
                property var scopes: ["all", "official", "thirdparty"]
                u: app.u
                height: parent.height
                wide: tools.width * 0.125
                names: ["All", "Official", "3rd-Party"]
                chosen: scopes.indexOf(app.selectedSourceScope)
                onPicked: app.selectedSourceScope = scopes[number]
            }
            LabelButton {
                width: tools.width * 0.16; height: parent.height
                text: app.selectedCategory === "App" ? "Apps" : app.selectedCategory
                onClicked: app.selectedCategory = app.categories[(app.categories.indexOf(app.selectedCategory) + 1) % app.categories.length]
            }
            LabelButton {
                width: tools.width * (app.searchQuery ? 0.16 : 0.27); height: parent.height
                text: app.searchQuery || "Search"
                label.textFormat: Text.PlainText
                onClicked: app.searchSheetOpen = true
            }
            LabelButton {
                visible: app.searchQuery !== ""
                width: tools.width * 0.11; height: parent.height
                text: "Clear"; onClicked: app.searchQuery = ""
            }
            LabelButton {
                width: tools.width * 0.195; height: parent.height
                text: app.compatibleOnly ? "Compatible ✓" : "Compatible"
                onClicked: app.compatibleOnly = !app.compatibleOnly
            }
        }
        NacText {
            visible: app.activeTab === "manage" && app.tweaksDisabled
            anchors.verticalCenter: parent.verticalCenter
            color: Theme.ambiance(Style, "color_orange", "#F59E0B")
            text: "Safe mode — tweaks disabled"
        }
        Row {
            visible: app.activeTab === "sources"
            height: parent.height
            enabled: app.canEdit
            LabelButton { width: 260 * u; height: parent.height; text: "Refresh All"; onClicked: app.sendRequest("sync", "") }
            LabelButton { width: 260 * u; height: parent.height; text: "Add Source"; onClicked: app.addSourceOpen = true }
        }
    }

    Quick.ListView {
        id: items
        anchors { top: tools.bottom; bottom: parent.bottom; left: parent.left; right: parent.right; leftMargin: 24 * u; rightMargin: bar.needed ? bar.width : 24 * u }
        clip: true
        boundsBehavior: Quick.Flickable.StopAtBounds
        property real line: app.activeTab === "settings" ? 108 * u : height / 5
        model: app.activeTab === "store" ? app.filteredCatalogModel : app.activeTab === "manage" ? app.installedList.length :
               app.activeTab === "sources" ? app.sourcesList.length : 4
        delegate: app.activeTab === "sources" ? repoDelegate : app.activeTab === "settings" ? settingsDelegate : packageDelegate
        NacText {
            anchors.centerIn: parent
            visible: !items.count
            color: Theme.ambiance(Style, "color_info", "#A8B5C2")
            text: app.activeTab === "manage" ? "No packages installed" : app.activeTab === "sources" ? "No sources" : "No matching packages"
        }
    }
    NacScroller {
        id: bar
        list: items
        line: items.line
        anchors { top: items.top; bottom: items.bottom; right: parent.right }
        width: 110 * u
    }
    Component {
        id: packageDelegate
        PackageCard {
            width: items.width; height: items.line
            u: app.u
            pkg: (app.activeTab === "manage" ? app.installedList[index] : modelData) || ({})
            mode: app.activeTab === "manage" ? "manage" : "store"
            property var job: app.jobForPackage(pkg.id)
            jobState: job.state
            jobPercent: job.percent
            jobPhase: job.phase
            compatible: !!pkg.example || app.isPackageCompatible(pkg)
            mediaCache: app.mediaCacheMap
            deviceInfo: app.device
            daemonOnline: app.daemonOnline
            busy: app.busyGlobal
            onClicked: app.selectedPkg = pkg
            onConfigureRequested: app.configuringPkg = pkg
            onToggleEnabled: app.sendRequest(enabled ? "enable" : "disable", pkgId)
        }
    }
    Component {
        id: repoDelegate
        Item {
            id: repoRow
            width: items.width; height: items.line
            property var repo: app.sourcesList[index] || ({})
            Column {
                anchors { left: parent.left; right: repoControls.left; verticalCenter: parent.verticalCenter }
                NacText {
                    width: parent.width; size: 31 * u
                    text: (repoRow.repo.name || repoRow.repo.id) + "  ·  " + (repoRow.repo.official ? "VERIFIED OFFICIAL" : "3RD-PARTY") +
                          "  ·  " + (repoRow.repo.status || "never")
                }
                NacText {
                    width: parent.width; size: 24 * u
                    color: repoRow.repo.error ? Theme.ambiance(Style, "color_orange", "#F59E0B") : Theme.ambiance(Style, "color_info", "#A8B5C2")
                    text: (repoRow.repo.package_count || 0) + " packages  ·  " + (repoRow.repo.error ? repoRow.repo.error + "  ·  " : "") + (repoRow.repo.url || "")
                }
            }
            Row {
                id: repoControls
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                enabled: app.canEdit
                ToggleSwitch {
                    anchors.verticalCenter: parent.verticalCenter
                    checkable: false
                    checked: !!repoRow.repo.enabled
                    onClicked: app.sendRequest(checked ? "source_disable" : "source_enable", "", undefined, -1, { source_id: repoRow.repo.id })
                }
                LabelButton {
                    visible: !repoRow.repo.official
                    width: 200 * u; height: items.line; text: "Remove"
                    onClicked: app.sendRequest("source_remove", "", undefined, -1, { source_id: repoRow.repo.id })
                }
            }
            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.ambiance(Style, "color_3", "#334155") }
        }
    }
    Component {
        id: settingsDelegate
        Item {
            width: items.width; height: items.line
            Column {
                anchors { left: parent.left; right: buttons.left; verticalCenter: parent.verticalCenter }
                NacText {
                    width: parent.width; size: 34 * u
                    text: ["Nactopus Store", "Repository Sync", "Boot Rescue", "System Info"][index]
                }
                NacText {
                    width: parent.width; size: 24 * u
                    color: index === 2 && app.tweaksDisabled ? Theme.ambiance(Style, "color_orange", "#F59E0B") : Theme.ambiance(Style, "color_info", "#A8B5C2")
                    text: index === 0 ? "v" + (app.stateData.nactopus_version || "") +
                              (app.selfUpdateInfo.available ? "  ·  Update " + app.selfUpdateInfo.version + "  " + Theme.formatChangelog(app.selfUpdateInfo.changelog) : "") :
                          index === 1 ? (app.officialSource.status || "Never synced") + "  ·  " + (app.officialSource.url || app.stateData.repo_url || "") :
                          index === 2 ? (app.tweaksDisabled ? "Safe mode" : "Active") + "  ·  Boots " + (app.rescueInfo.boot_count || 0) +
                              (app.stateData.nand_minimal ? "  ·  Minimal storage use — no local logs or backups" : "") :
                          (app.device.wave || "") + "  ·  " + (app.device.firmware || "") + "  ·  SSH diagnostics: tools/deploy.py diag"
                }
            }
            Row {
                id: buttons
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                enabled: app.canEdit
                LabelButton {
                    visible: index < 2
                    width: 200 * u; height: items.line
                    text: index === 0 ? "Check" : "Refresh"
                    onClicked: if (index === 0) app.sendRequest("check_self_update", ""); else app.sendRequest("sync", "")
                }
                LabelButton {
                    visible: index === 0 && !!app.selfUpdateInfo.available
                    width: 200 * u; height: items.line; text: "Update"
                    onClicked: app.enqueueJob("self_update", "", "")
                }
            }
            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.ambiance(Style, "color_3", "#334155") }
        }
    }

    AddSourceSheet {
        id: addSourceSheet
        open: app.addSourceOpen
        busy: app.busyGlobal
        daemonOnline: app.daemonOnline
        u: app.u
        onCloseRequested: app.addSourceOpen = false
        onSubmitRequested: app.sendRequest("source_add", "", undefined, -1, { url: url })
    }

    SearchKeyboardSheet {
        id: searchSheet
        open: app.searchSheetOpen
        queryText: app.searchQuery
        u: app.u
        onOpenChanged: if (open) queryText = app.searchQuery
        onCloseRequested: app.searchSheetOpen = false
        onQuerySubmitted: {
            app.searchQuery = query
            app.searchSheetOpen = false
        }
    }

    UpdatePromptDialog {
        id: updatePromptDialog
        open: app.promptShouldOpen
        updatePrompt: app.stateData.update_prompt || null
        busy: app.busyGlobal || !!(app.activeJobInfo)
        daemonOnline: app.daemonOnline
        u: app.u
        onUpdateNowRequested: {
            app.localPromptDismissed = true
            app.sendQuickAction("update_all", { include_self: true })
        }
        onSkipRequested: {
            app.localPromptDismissed = true
            app.sendQuickAction("dismiss_update_prompt", {})
        }
    }

    PackageDetailSheet {
        id: detailSheet
        pkg: app.selectedPkg
        deviceInfo: app.stateData.device || ({})
        installedList: app.installedList
        mediaCache: app.mediaCacheMap
        activeJob: app.activeJobInfo
        queueList: app.queueList
        daemonOnline: app.daemonOnline
        isOnline: app.isOnline
        installedIds: app.installedIdList()
        busy: app.busyGlobal
        u: app.u
        onCloseRequested: app.selectedPkg = null
        onInstallRequested: app.enqueueJob("install", pkg.id, pkg.source_id || "")
        onUpdateRequested: app.enqueueJob("update", pkg.id, pkg.source_id || "")
        onRemoveRequested: app.enqueueJob("uninstall", pkg.id, pkg.source_id || "")
        onMediaRequested: app.sendQuickAction("fetch_media", { package: pkgId, urls: urls })
        onCancelQueuedRequested: app.sendQuickAction("queue_cancel", { package: pkgId, job_id: "" })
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
