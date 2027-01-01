// Nactopus — Native Homebrew Store & Tweak Manager for PSA NAC head units.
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

    readonly property real u: height > 0 ? height / 719 : 1
    property string activeTab: "store"        // "store" | "manage" | "sources" | "settings"
    property bool addSourceOpen: false
    property string selectedSourceScope: "all"
    readonly property var sourcesList: (stateData && stateData.sources) ? stateData.sources : []
    property string selectedCategory: "All"   // "All" | "app" | "interface" | "audio" | "camera" | "utility"
    property string searchQuery: ""
    property bool searchSheetOpen: false
    property bool compatibleOnly: false
    property bool localPromptDismissed: false
    property var dismissedPromptIds: ({})
    property double pendingStartedAt: 0
    property double pendingLastProgressAt: 0
    property double lastProgressElapsed: -1
    property int lastProgressStep: -1
    readonly property int execIdleTimeoutMs: 150000
    readonly property int execMaxTimeoutMs: 600000
    property string pendingQuickId: ""
    property int quickSeq: 0
    property var requestedIcons: ({})
    property bool wasOnline: false
    property var filteredCatalogModel: []
    property string lastCatalogSig: ""
    property var modalStack: []
    property int modalCount: 0
    property string lastFocusTarget: "store"
    property var pendingPlan: null
    property var sourcePreview: null
    property string previewInvalidation: ""
    property string lastSourceSignature: ""
    property var pendingReset: null
    property bool confirmOpen: false
    property bool reinstallSheetOpen: false
    property bool myAppsOpen: false
    property bool sourceSyncOpen: false
    property bool discoverOpen: false
    property var directorySources: []
    property bool directoryLoading: false
    property string directoryError: ""
    property bool localPendingReboot: false
    property string pendingQuickAction: ""
    property string pendingSourceId: ""
    property string pendingOperation: ""
    property var pendingValues: null
    property bool pendingIncludeSelf: false
    property int requestSeq: 0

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
        nactopus_version: "",
        nand_minimal: true,
        last_ack_id: "",
        repo_url: "https://repo.nactopus.org/index.json",
        device: { wave: "Wave 4", firmware: "Unknown", hardware: [] },
        rescue: { backup_available: false, available: false, boot_count: 0, overlay_disabled: false, tweaks_disabled: false, last_backup: "Minimal storage use", partition_ok: true },
        sources: [],
        catalog: [],
        installed: [],
        active_job: null,
        queue: [],
        self_update: { current_version: "", available: false, version: "", changelog: "", requires_reboot: false, requires_reinstall: false, reinstall_instructions: "", checked: false, applied_version: "", error: "" },
        update_prompt: { pending: false, dismissed: false, checked_this_boot: false, self_update: { available: false, version: "", changelog: "" }, package_updates: [], total_count: 0 },
        media_cache: ({}),
        busy: false,
        busy_pkg: "",
        last_status: "",
        last_request: { id: "", action: "", ok: true, error: "" },
        last_result: null,
        prompt: null,
        reboot_required: false,
        pending_reboot: false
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
    property bool pollInFlight: false
    property double pollStartedAt: 0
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
    readonly property bool actionableSelfUpdate: !!(selfUpdateInfo && selfUpdateInfo.available === true && selfUpdateInfo.requires_reinstall !== true)
    readonly property bool reinstallRequired: !!(selfUpdateInfo && selfUpdateInfo.requires_reinstall === true)
    readonly property bool pendingReboot: {
        if (app.localPendingReboot) return true
        var sd = app.stateData || {}
        if (sd.reboot_required === true || sd.pending_reboot === true || sd.reboot_pending === true) return true
        if (sd.device && sd.device.reboot_required === true) return true
        var su = sd.self_update || {}
        if (su.requires_reboot === true) return true
        var list = sd.installed || []
        for (var i = 0; i < list.length; i++) {
            if (list[i] && (list[i].reboot_needed === true || list[i].reboot_required === true)) return true
        }
        return false
    }
    readonly property bool promptShouldOpen: !!(stateData && stateData.update_prompt && stateData.update_prompt.pending && !stateData.update_prompt.dismissed && !localPromptDismissed && app.modalCount === 0)
    readonly property var activePromptData: {
        var p = stateData ? stateData.prompt : null
        if (!p || typeof p !== "object") return null
        var pid = typeof p.id === "string" ? p.id.replace(/^\s+|\s+$/g, "") : ""
        if (pid === "") return null
        if (app.dismissedPromptIds && app.dismissedPromptIds[pid] === true) return null
        return p
    }
    readonly property bool promptDialogOpen: app.activePromptData !== null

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

    function canSelfUpdateInPlace() {
        var su = (app.stateData && app.stateData.self_update) ? app.stateData.self_update : null
        if (!su && app.selfUpdateInfo) su = app.selfUpdateInfo
        return !!(su && su.available === true && su.requires_reinstall !== true)
    }

    function updateCount() {
        var count = 0
        var list = app.installedList || []
        for (var i = 0; i < list.length; i++) {
            if (list[i] && list[i].update_available === true) count++
        }
        if (app.canSelfUpdateInPlace()) count++
        return count
    }

    function jobMatches(job, pkgId, sourceId) {
        if (!job || job.package !== pkgId) return false
        if (!sourceId) return true
        if (!job.source_id) return true
        return job.source_id === sourceId
    }

    function jobForPackage(pkgId, sourceId) {
        if (!pkgId) return { state: "", percent: 0, phase: "", id: "" }
        var activeJob = app.stateData ? app.stateData.active_job : null
        if (jobMatches(activeJob, pkgId, sourceId)) {
            return {
                state: "active",
                percent: typeof activeJob.percent === "number" ? activeJob.percent : 0,
                phase: activeJob.phase || "",
                id: activeJob.id || ""
            }
        }
        var q = (app.stateData && app.stateData.queue) ? app.stateData.queue : []
        for (var i = 0; i < q.length; i++) {
            if (jobMatches(q[i], pkgId, sourceId)) {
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

    function activeProgressText() {
        var job = app.activeJobInfo
        if (!job) return ""
        var prog = (app.stateData && app.stateData.progress && typeof app.stateData.progress === "object")
            ? app.stateData.progress : null
        var parts = [app.jobActionLabel(job)]
        var pct = typeof job.percent === "number" ? job.percent : ((prog && typeof prog.percent === "number") ? prog.percent : 0)
        parts.push(String(pct) + "%")
        var stepIdx = (typeof job.step_index === "number") ? job.step_index
            : ((prog && typeof prog.step_index === "number") ? prog.step_index : -1)
        var stepTotal = (typeof job.step_total === "number") ? job.step_total
            : ((prog && typeof prog.step_total === "number") ? prog.step_total : -1)
        if (stepIdx > 0 && stepTotal > 0)
            parts.push("Step " + String(stepIdx) + "/" + String(stepTotal))
        var phaseText = job.detail || job.phase || (prog ? (prog.detail || prog.phase || "") : "")
        if (phaseText) parts.push(String(phaseText))
        return parts.join("  ")
    }

    function markPromptDismissed(promptId) {
        var pid = String(promptId === null || promptId === undefined ? "" : promptId).replace(/^\s+|\s+$/g, "")
        if (pid === "") return ""
        var next = {}
        if (app.dismissedPromptIds && typeof app.dismissedPromptIds === "object") {
            for (var k in app.dismissedPromptIds) {
                if (Object.prototype.hasOwnProperty.call(app.dismissedPromptIds, k))
                    next[k] = app.dismissedPromptIds[k]
            }
        }
        next[pid] = true
        app.dismissedPromptIds = next
        return pid
    }

    function answerPrompt(promptId, value) {
        var pid = app.markPromptDismissed(promptId)
        if (pid === "") return false
        return app.sendQuickAction("prompt_answer", {
            prompt_id: pid,
            value: value === null || value === undefined ? "" : String(value),
            cancelled: false
        })
    }

    function dismissPrompt(promptId) {
        var pid = app.markPromptDismissed(promptId)
        if (pid === "") return false
        return app.sendQuickAction("prompt_answer", {
            prompt_id: pid,
            value: "",
            cancelled: true
        })
    }

    function handleExecTimeout() {
        if (!app.pendingRequestId) return
        var now = Date.now()
        var idleCap = app.execIdleTimeoutMs > 0 ? app.execIdleTimeoutMs : 150000
        var maxCap = app.execMaxTimeoutMs > 0 ? app.execMaxTimeoutMs : 600000
        var totalElapsed = app.pendingStartedAt > 0 ? (now - app.pendingStartedAt) : 0
        var idleElapsed = app.pendingLastProgressAt > 0 ? (now - app.pendingLastProgressAt) : totalElapsed
        if (totalElapsed >= maxCap) {
            app.failPending("Request exceeded maximum runtime of " + String(Math.round(maxCap / 1000)) + "s. Check status before retrying.")
            return
        }
        var daemonBusyNow = !!(app.stateData && (app.stateData.busy || app.stateData.busy_pkg))
        if (daemonBusyNow && idleElapsed < idleCap && totalElapsed < maxCap) {
            execTimeout.restart()
            return
        }
        app.failPending("Request did not report progress within " + String(Math.round(idleCap / 1000)) + "s. Check status before retrying.")
    }

    // ==================== FILE IPC (/tmp/nactopus) ====================
    function findInstalledById(pkgId, sourceId) {
        for (var i = 0; i < installedList.length; i++) {
            var installed = installedList[i]
            if (!installed || installed.id !== pkgId) continue
            if (!sourceId) return installed
            var sid = installed.source_id || "official"
            if (sid === sourceId) return installed
        }
        return null
    }

    function packageKey(pkg) {
        if (!pkg) return ""
        return String(pkg.source_id || "") + "|" + String(pkg.id || "")
    }

    function syncOpenSheets(saved, donePkg, doneRev) {
        if (app.selectedPkg) {
            var selId = app.selectedPkg.id
            var origin = app.selectedPkg.source_id
            var latest = findInstalledById(selId, origin)
            for (var i = 0; i < app.catalogList.length; i++) {
                if (app.catalogList[i].id === selId && (!origin || app.catalogList[i].source_id === origin)) {
                    latest = app.catalogList[i]
                    break
                }
            }
            if (JSON.stringify(app.selectedPkg) !== JSON.stringify(latest)) {
                app.selectedPkg = latest
                if (latest === null && app.topModal && app.topModal() === "detail") app.popModal("detail")
            }
        }
        if (app.configuringPkg) {
            if (saved && app.configuringPkg.id === donePkg && settingsView.draftRevision === doneRev)
                settingsView.dirty = false
            var current = findInstalledById(app.configuringPkg.id, app.configuringPkg.source_id)
            if (saved || JSON.stringify(app.configuringPkg) !== JSON.stringify(current)) {
                app.configuringPkg = current
                if (current === null && app.topModal && app.topModal() === "settings") app.popModal("settings")
            }
        }
    }

    function clearPending() {
        ackTimeout.stop()
        execTimeout.stop()
        app.pendingRequestId = ""
        app.pendingPackageId = ""
        app.pendingAction = ""
        app.pendingSettingsRev = -1
        app.pendingSourceId = ""
        app.pendingOperation = ""
        app.pendingValues = null
        app.pendingIncludeSelf = false
        app.pendingAcked = false
        app.pendingStartedAt = 0
        app.pendingLastProgressAt = 0
        app.lastProgressElapsed = -1
        app.lastProgressStep = -1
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
        if (app.pendingAction === "fetch_directory") {
            app.directoryLoading = false
            app.directoryError = message
        }
        if (app.pendingAction === "source_add" || app.pendingAction === "source_preview") {
            if (typeof addSourceSheet !== "undefined" && addSourceSheet) addSourceSheet.errorMessage = message
        }
        if ((app.pendingAction === "plan" || app.pendingAction === "apply_plan") && app.pendingPlan) {
            var clone = {}
            for (var k in app.pendingPlan) if (app.pendingPlan.hasOwnProperty(k)) clone[k] = app.pendingPlan[k]
            clone.errorMessage = message
            clone.stale = app.pendingAction === "apply_plan"
            app.pendingPlan = clone
        }
        if (app.pendingAction !== "fetch_directory") app.lastError = message
        feedbackFor(app.pendingPackageId, "Error: " + message)
        clearPending()
    }

    function refreshCatalogModel() {
        var next = app.filteredCatalog()
        var parts = []
        for (var i = 0; i < next.length; i++) {
            var p = next[i]
            parts.push(String(p.id || "") + "|" + String(p.source_id || "") + "|" + String(p.version || "") + "|" +
                       String(p.name || "") + "|" + String(p.author || "") + "|" + String(p.summary || "") + "|" +
                       String(p.category || "") + "|" + String(p.source_name || "") + "|" +
                       (p.installed ? "1" : "0") + (p.update_available ? "1" : "0") + (p.quarantined ? "1" : "0") +
                       (p.compatible === false ? "0" : "1") + (p.enabled ? "1" : "0") +
                       (p.verified === true ? "1" : "0") + (p.stale === true ? "1" : "0") +
                       (p.install_allowed === true ? "1" : "0") + (p.trusted_unsigned === true ? "1" : "0") +
                       (p.reboot_needed === true ? "1" : "0") + (p.example === true ? "1" : "0") +
                       "|" + String(p.icon || "") + "|" + String(p.icon_url || ""))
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

    function topModal() {
        return (app.modalStack && app.modalStack.length) ? app.modalStack[app.modalStack.length - 1] : ""
    }

    function refreshModalCount() {
        app.modalCount = app.modalStack ? app.modalStack.length : 0
    }

    function restoreFocus() {
        app.lastFocusTarget = app.topModal()
        try { if (typeof app.forceActiveFocus === "function") app.forceActiveFocus() } catch (e) {}
        try { if (typeof focusAnchor !== "undefined" && focusAnchor && focusAnchor.forceActiveFocus) focusAnchor.forceActiveFocus() } catch (e) {}
    }

    function pushModal(name) {
        if (!app.modalStack) app.modalStack = []
        if (app.topModal() === name) return
        var idx = app.modalStack.indexOf(name)
        if (idx >= 0) app.modalStack.splice(idx, 1)
        app.modalStack.push(name)
        app.modalStack = app.modalStack.slice()
        app.refreshModalCount()
    }

    function popModal(name) {
        if (!app.modalStack) app.modalStack = []
        var idx = app.modalStack.lastIndexOf(name)
        if (idx >= 0) app.modalStack.splice(idx, 1)
        app.modalStack = app.modalStack.slice()
        app.refreshModalCount()
        app.restoreFocus()
    }

    function openDetail(pkg) {
        if (!pkg) return
        var top = app.topModal()
        if (top !== "" && top !== "detail") return
        app.selectedPkg = pkg
        app.pushModal("detail")
    }

    function closeDetail() {
        app.selectedPkg = null
        app.popModal("detail")
    }

    function openSettings(pkg) {
        if (!pkg) return
        var top = app.topModal()
        if (top !== "" && top !== "settings") return
        app.configuringPkg = pkg
        app.pushModal("settings")
    }

    function closeSettings() {
        app.configuringPkg = null
        app.popModal("settings")
    }

    function openSearch() {
        if (app.topModal() !== "") return
        app.searchSheetOpen = true
        app.pushModal("search")
    }

    function closeSearch() {
        app.searchSheetOpen = false
        app.popModal("search")
    }

    function openAddSource() {
        if (app.topModal() !== "") return
        app.addSourceOpen = true
        app.sourcePreview = null
        app.previewInvalidation = ""
        if (typeof addSourceSheet !== "undefined" && addSourceSheet) {
            addSourceSheet.errorMessage = ""
            addSourceSheet.invalidationMessage = ""
        }
        app.pushModal("addSource")
    }

    function closeAddSource() {
        app.addSourceOpen = false
        app.sourcePreview = null
        app.previewInvalidation = ""
        if (typeof addSourceSheet !== "undefined" && addSourceSheet) addSourceSheet.errorMessage = ""
        app.popModal("addSource")
    }

    function openAddSourceWithUrl(url, autoPreview) {
        var value = String(url === null || url === undefined ? "" : url).replace(/^\s+|\s+$/g, "")
        if (value === "" || app.topModal() !== "") return false
        app.addSourceOpen = true
        app.sourcePreview = null
        app.previewInvalidation = ""
        if (typeof addSourceSheet !== "undefined" && addSourceSheet) {
            addSourceSheet.errorMessage = ""
            addSourceSheet.invalidationMessage = ""
        }
        app.pushModal("addSource")
        if (typeof addSourceSheet !== "undefined" && addSourceSheet &&
                typeof addSourceSheet.openWithUrl === "function") {
            addSourceSheet.openWithUrl(value, autoPreview === true)
        } else {
            if (typeof addSourceSheet !== "undefined" && addSourceSheet) addSourceSheet.urlText = value
            if (autoPreview === true) app.requestSourcePreview(value, "")
        }
        return true
    }

    function loadDirectory() {
        if (!app.daemonOnline) {
            app.directoryLoading = false
            app.directoryError = "Daemon is offline. Connect to load community sources."
            return false
        }
        if (app.pendingRequestId !== "" || app.busyGlobal) {
            app.directoryLoading = false
            app.directoryError = "Another operation is in progress. Try Refresh again."
            return false
        }
        app.directoryLoading = true
        app.directoryError = ""
        var ok = app.sendRequest("fetch_directory", "")
        if (!ok) {
            app.directoryLoading = false
            app.directoryError = "Could not request community sources."
        }
        return ok
    }

    function openDiscoverSources() {
        if (app.topModal() !== "") return false
        app.discoverOpen = true
        app.pushModal("discover")
        if (!app.daemonOnline) {
            app.directoryLoading = false
            app.directoryError = "Daemon is offline. Connect to load community sources."
            return true
        }
        app.loadDirectory()
        return true
    }

    function closeDiscoverSources() {
        app.discoverOpen = false
        app.directoryLoading = false
        app.popModal("discover")
    }

    function addDiscoveredSource(url) {
        var value = String(url === null || url === undefined ? "" : url).replace(/^\s+|\s+$/g, "")
        if (value === "") return false
        if (app.discoverOpen) {
            app.discoverOpen = false
            if (app.topModal() === "discover") app.popModal("discover")
        }
        return app.openAddSourceWithUrl(value, true)
    }

    function openPlanApproval(plan) {
        app.pendingPlan = plan
        app.pushModal("plan")
    }

    function closePlanApproval() {
        app.pendingPlan = null
        app.popModal("plan")
    }

    function openReinstall() {
        app.reinstallSheetOpen = true
        app.pushModal("reinstall")
    }

    function closeReinstall() {
        app.reinstallSheetOpen = false
        app.popModal("reinstall")
    }

    function openConfirm() {
        app.confirmOpen = true
        app.pushModal("confirm")
    }

    function closeConfirm() {
        app.confirmOpen = false
        app.popModal("confirm")
    }

    function openMyApps() {
        if (!app.daemonOnline || app.topModal() !== "") return
        app.myAppsOpen = true
        app.pushModal("myApps")
    }

    function closeMyApps() {
        app.myAppsOpen = false
        app.popModal("myApps")
    }

    function openSourceSync() {
        if (app.topModal() !== "") return
        app.sourceSyncOpen = true
        app.pushModal("sourceSync")
    }

    function closeSourceSync() {
        app.sourceSyncOpen = false
        app.popModal("sourceSync")
    }

    function handleBack() {
        if (app.promptDialogOpen && app.activePromptData && app.activePromptData.id) {
            app.dismissPrompt(app.activePromptData.id)
            return
        }
        var top = app.topModal()
        if (top === "detail") app.closeDetail()
        else if (top === "search") app.closeSearch()
        else if (top === "addSource") app.closeAddSource()
        else if (top === "settings") app.closeSettings()
        else if (top === "plan") app.closePlanApproval()
        else if (top === "confirm") app.closeConfirm()
        else if (top === "reinstall") app.closeReinstall()
        else if (top === "myApps") app.closeMyApps()
        else if (top === "sourceSync") app.closeSourceSync()
        else if (top === "discover") app.closeDiscoverSources()
        else app.closeRequested()
    }

    function isBuiltInOfficialId(id) {
        return id === "nactopus" || id === "official"
    }

    function defaultOfficialSource(id) {
        var officialUrl = (app.stateData && app.stateData.repo_url) ? app.stateData.repo_url : "https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json"
        if (id === "nactopus") {
            return { id: "nactopus", name: "Nactopus", url: "https://github.com/rootedetc/Nactopus",
                     official: true, removable: false, bundled_official: true, enabled: true, verified: false,
                     browse_only: false, unsigned: false, install_allowed: true, trusted_unsigned: false,
                     status: "never", stale: false, package_count: 0, last_success: null, last_attempt: null,
                     error: "", error_code: "", http_status: null }
        }
        return { id: "official", name: "Nactopus Demo Source", url: officialUrl, official: true,
                 removable: true, bundled_official: true, enabled: true, verified: false, browse_only: false,
                 unsigned: false, install_allowed: true, trusted_unsigned: false, status: "never", stale: false,
                 package_count: 0, last_success: null, last_attempt: null, error: "", error_code: "",
                 http_status: null }
    }

    function buildDisplaySources() {
        var list = app.sourcesList || []
        var hasNactopus = false
        var hasOfficial = false
        for (var i = 0; i < list.length; i++) {
            if (list[i] && list[i].official === true && list[i].id === "nactopus") hasNactopus = true
            if (list[i] && list[i].official === true && list[i].id === "official") hasOfficial = true
        }
        var out = []
        // Both built-in sources bootstrap an empty list. Once the daemon
        // returns rows, the non-removable main Nactopus source is always shown
        // while the removable Nactopus Demo Source is only shown when
        // still configured, so removing it keeps it removed.
        if (!hasNactopus) out.push(app.defaultOfficialSource("nactopus"))
        if (!hasOfficial && list.length === 0) out.push(app.defaultOfficialSource("official"))
        for (var j = 0; j < list.length; j++) out.push(list[j])
        out.sort(function(a, b) {
            var aMain = !!(a && (a.id === "nactopus" || a.kind === "self_update"))
            var bMain = !!(b && (b.id === "nactopus" || b.kind === "self_update"))
            if (aMain !== bMain) return aMain ? -1 : 1
            var an = String((a && (a.name || a.id)) || "").toLowerCase()
            var bn = String((b && (b.name || b.id)) || "").toLowerCase()
            if (an < bn) return -1
            if (an > bn) return 1
            var aid = String((a && a.id) || "").toLowerCase()
            var bid = String((b && b.id) || "").toLowerCase()
            if (aid < bid) return -1
            if (aid > bid) return 1
            return 0
        })
        return out
    }

    function findOfficialSource() {
        var list = app.buildDisplaySources()
        var officialRow = null
        for (var i = 0; i < list.length; i++) {
            var row = list[i]
            if (!row || row.official !== true) continue
            if (row.id === "nactopus") return row
            if (row.id === "official" && !officialRow) officialRow = row
        }
        return officialRow || ({})
    }

    function sourceVerified(row) {
        if (typeof Theme !== "undefined" && Theme && Theme.isVerifiedSource)
            return Theme.isVerifiedSource(row)
        if (!row || typeof row !== "object") return false
        if (row.verified !== true) return false
        if (row.browse_only === true || row.unsigned === true) return false
        if (row.signature_verified === false || row.key_changed === true) return false
        if (row.signature_status !== undefined && row.signature_status !== null) {
            var st = String(row.signature_status).toLowerCase()
            if (st !== "verified" && st !== "valid") return false
        }
        return true
    }

    // Trusted built-in official rows are the genuine bundled "nactopus" main
    // source and the "official" showcase repository. Each ID must be unique;
    // spoofed/duplicate official flags and failed keys never qualify.
    function isTrustedOfficialRow(row, list) {
        if (!row || typeof row !== "object") return false
        if (row.official !== true) return false
        if (!app.isBuiltInOfficialId(row.id)) return false
        var src = (list && list.length !== undefined) ? list : app.displaySources
        var officialCount = 0
        for (var i = 0; i < src.length; i++) {
            var item = src[i]
            if (item && item.official === true && item.id === row.id) officialCount++
        }
        if (officialCount !== 1) return false
        if (row.bundled_official === false || row.bundled === false || row.spoof === true) return false
        if (row.key_changed === true) return false
        if (row.error_code === "key_changed" || row.error_code === "bad_signature") return false
        if (row.signature_status !== undefined && row.signature_status !== null) {
            var st = String(row.signature_status).toLowerCase()
            if (st === "invalid" || st === "bad" || st === "failed" || st === "error") return false
        }
        return true
    }

    function isSoleOfficialSource(row, list) {
        return app.isTrustedOfficialRow(row, list)
    }

    // The octopus crest is reserved for genuine bundled official sources.
    function isGenuineBundledOfficial(row, list) {
        return app.isTrustedOfficialRow(row, list)
    }

    function sourceTrustedUnsigned(row) {
        if (typeof Theme !== "undefined" && Theme && Theme.isTrustedUnsigned)
            return Theme.isTrustedUnsigned(row)
        if (!row || typeof row !== "object" || app.sourceVerified(row)) return false
        return row.trusted_unsigned === true
    }

    function sourceInstallAllowed(row) {
        if (typeof Theme !== "undefined" && Theme && Theme.isInstallAllowed)
            return Theme.isInstallAllowed(row)
        if (!row || typeof row !== "object") return false
        if (typeof row.install_allowed === "boolean") return row.install_allowed
        if (row.trusted_unsigned === true) return true
        if (row.browse_only === true || row.unsigned === true) return false
        return row.verified === true
    }

    // Existing unsigned third-party feeds added before optional signing can be
    // reapproved through the same preview/source-confirm --trust-unsigned flow.
    function sourceNeedsUnsignedApproval(row) {
        if (!row || typeof row !== "object") return false
        if (row.official === true) return false
        if (app.sourceVerified(row)) return false
        if (row.trusted_unsigned === true || row.install_allowed === true) return false
        if (row.key_changed === true) return false
        if (row.error_code === "key_changed" || row.error_code === "bad_signature" || row.error_code === "unsigned") return false
        if (row.signature_status !== undefined && row.signature_status !== null) {
            var st = String(row.signature_status).toLowerCase()
            if (st === "invalid" || st === "bad" || st === "failed" || st === "error") return false
        }
        return true
    }

    function sourceNeedsReapproval(row) {
        return app.sourceNeedsUnsignedApproval(row)
    }

    function sourceBadgeKind(row, list) {
        var verified = app.sourceVerified(row)
        if (verified && !app.isGenuineBundledOfficial(row, list)) return "community"
        if (!verified && !app.isGenuineBundledOfficial(row, list)) return ""
        if (!verified && !app.sourceInstallAllowed(row) && !app.sourceTrustedUnsigned(row)) return ""
        return "official"
    }

    function sourceBadgeAsset(row, list) {
        var kind = app.sourceBadgeKind(row, list)
        if (kind === "official") return "assets/verified-official.png"
        if (kind === "community") return "assets/verified-community.png"
        return ""
    }

    function isFeaturedCommunitySource(row) {
        return !!(row && typeof row === "object" && row.official !== true &&
                  (row.featured === true || row.bundled === true))
    }

    function sourceBadgeLabel(row, list) {
        var kind = app.sourceBadgeKind(row, list)
        var featured = !!(row && row.official !== true && row.featured === true)
        if (kind === "official") return app.sourceVerified(row) ? "VERIFIED OFFICIAL" : "OFFICIAL"
        if (kind === "community") return featured ? "FEATURED COMMUNITY" : "VERIFIED COMMUNITY"
        if (app.isTrustedOfficialRow(row, list)) return "OFFICIAL · BROWSE-ONLY"
        if (app.sourceTrustedUnsigned(row) || app.sourceInstallAllowed(row))
            return featured ? "FEATURED · UNSIGNED" : "UNSIGNED"
        return featured ? "FEATURED · BROWSE-ONLY" : "COMMUNITY · BROWSE-ONLY"
    }

    function sourceIsFailed(row) {
        if (!row || row.enabled === false) return false
        if (app.isSelfUpdateSource(row) && app.isSelfUpdateCalmStatus(row)) return false
        if (row.stale === true) return true
        if (row.error_code || row.error) return true
        var st = String(row.status || "").toLowerCase()
        return st === "error" || st === "failed" || st === "stale"
    }

    function sourceIsSynced(row) {
        if (!row || row.enabled === false) return false
        if (app.sourceIsFailed(row)) return false
        return String(row.status || "").toLowerCase() === "synced"
    }

    function summarizeSources(list) {
        var src = (list && list.length !== undefined) ? list : app.displaySources
        var total = 0
        var enabled = 0
        var synced = 0
        var failed = 0
        var disabled = 0
        var pending = 0
        for (var i = 0; i < src.length; i++) {
            var row = src[i]
            if (!row || typeof row !== "object") continue
            total++
            if (row.enabled === false) { disabled++; continue }
            enabled++
            if (app.sourceIsFailed(row)) failed++
            else if (app.sourceIsSynced(row)) synced++
            else pending++
        }
        return {
            total: total,
            enabled: enabled,
            synced: synced,
            failed: failed,
            disabled: disabled,
            pending: pending
        }
    }

    function sourceSyncSummaryText(list) {
        var s = app.summarizeSources(list)
        if (s.total === 0) return "No sources"
        if (s.enabled === 0) return s.disabled + " disabled"
        var parts = []
        if (s.synced > 0 || (s.failed === 0 && s.pending === 0))
            parts.push(s.synced + " synced")
        if (s.failed > 0)
            parts.push(s.failed + " failed")
        if (s.pending > 0)
            parts.push(s.pending + " pending")
        return parts.join(" · ")
    }

    function sourceRowStatusText(repo) {
        if (!repo) return "Pending"
        if (repo.enabled === false) return "Disabled"
        if (app.isSelfUpdateSource(repo)) {
            if (app.isSelfUpdateCalmStatus(repo)) return "No update published yet"
            var selfSt = String(repo.status || "").toLowerCase()
            if (selfSt === "synced" || selfSt === "ok") return ""
            return selfSt === "" || selfSt === "never" ? "Pending" : ""
        }
        if (repo.stale === true) return "Stale"
        if (repo.error_code || repo.error) return "Error"
        var st = String(repo.status || "").toLowerCase()
        if (st === "error" || st === "failed" || st === "stale") return "Error"
        if (st === "synced") return ""
        return "Pending"
    }

    function isSelfUpdateSource(row) {
        return !!(row && typeof row === "object" && row.id === "nactopus")
    }

    function isSelfUpdateCalmStatus(row) {
        if (!app.isSelfUpdateSource(row)) return false
        var code = String(row.error_code || "").toLowerCase()
        var st = String(row.status || "").toLowerCase()
        return code === "not_found" || code === "error" || st === "not_found" || st === "error" || st === "failed" || st === "stale"
    }

    function sourceRowMetaLine(repo, list) {
        if (!repo) return ""
        var parts = []
        if (app.isSelfUpdateSource(repo)) {
            parts.push("Store self-updates")
            parts.push("System source")
            if (repo.enabled === false) parts.push("Disabled")
            else if (app.isSelfUpdateCalmStatus(repo)) parts.push("No update published yet")
            return parts.join("  ·  ")
        }
        var count = repo.package_count || 0
        parts = [count === 1 ? "1 package" : (String(count) + " packages")]
        var official = app.isTrustedOfficialRow(repo, list)
        var verified = app.sourceVerified(repo)
        var allowed = app.sourceInstallAllowed(repo)
        if (official) parts.push("Official")
        else if (repo.official === false || verified || app.isFeaturedCommunitySource(repo))
            parts.push(repo.featured === true ? "Featured community" : "Community")
        if (!allowed) parts.push("Browse-only")
        else if (!verified && !official) parts.push("Unsigned")
        var st = app.sourceRowStatusText(repo)
        if (st !== "") parts.push(st)
        return parts.join("  ·  ")
    }

    function sourceSignatureFor(data) {
        var parts = []
        var sources = (data && data.sources) ? data.sources : []
        for (var i = 0; i < sources.length; i++) {
            var s = sources[i] || {}
            parts.push([s.id, s.url, s.enabled, s.verified, s.browse_only, s.unsigned, s.key_changed,
                        s.install_allowed, s.trusted_unsigned, s.signature_verified, s.signature_status,
                        s.stale, s.status, s.last_success, s.last_attempt, s.error_code, s.http_status,
                        s.fingerprint, s.key_fingerprint, s.package_count].join(":"))
        }
        parts.push("--catalog--")
        var catalog = (data && data.catalog) ? data.catalog : []
        for (var j = 0; j < catalog.length; j++) {
            var p = catalog[j] || {}
            parts.push([p.id, p.source_id, p.version, p.sha256, p.payload_sha256, p.verified, p.stale,
                        p.install_allowed, p.trusted_unsigned].join(":"))
        }
        return parts.join("|")
    }

    function invalidatePreviewIfChanged(data) {
        var sig = app.sourceSignatureFor(data)
        if (!app.lastSourceSignature) {
            app.lastSourceSignature = sig
            return
        }
        if (sig === app.lastSourceSignature) return
        app.lastSourceSignature = sig
        if (app.sourcePreview) {
            app.sourcePreview = null
            app.previewInvalidation = "Catalog or key changed. Preview again."
            if (typeof addSourceSheet !== "undefined" && addSourceSheet)
                addSourceSheet.invalidationMessage = app.previewInvalidation
        }
    }

    function requestSourcePreview(url, pem) {
        if (!url) return false
        var extra = { url: String(url) }
        var trimmedPem = String(pem === null || pem === undefined ? "" : pem).replace(/^\s+|\s+$/g, "")
        if (trimmedPem !== "") extra.pem = trimmedPem
        app.sourcePreview = null
        app.previewInvalidation = ""
        if (typeof addSourceSheet !== "undefined" && addSourceSheet) {
            addSourceSheet.errorMessage = ""
            addSourceSheet.invalidationMessage = ""
        }
        return app.sendRequest("source_preview", "", undefined, -1, extra)
    }

    function confirmSourceAdd(url, token, fingerprint, pem, trustUnsigned) {
        // Signed previews confirm with preview_token + fingerprint. Unsigned
        // third-party previews (including reapproval of an existing feed) send
        // preview_token + trust_unsigned:true after the plain-language
        // confirmation, so the daemon invokes source-confirm ... --trust-unsigned.
        // Legacy callers with neither token nor fingerprint keep source-add.
        var extra = { url: String(url || "") }
        var preview = app.sourcePreview
        if (preview && (preview.key_changed === true || preview.error_code === "key_changed" || preview.error_code === "bad_signature" ||
            (preview.signature_status !== undefined && preview.signature_status !== null &&
             (String(preview.signature_status).toLowerCase() === "invalid" || String(preview.signature_status).toLowerCase() === "bad" ||
              String(preview.signature_status).toLowerCase() === "failed" || String(preview.signature_status).toLowerCase() === "error"))))
            return false
        var fp = String(fingerprint === null || fingerprint === undefined ? "" : fingerprint).replace(/^\s+|\s+$/g, "")
        var tok = String(token === null || token === undefined ? "" : token)
        if (fp !== "" && tok !== "") {
            extra.preview_token = tok
            extra.fingerprint = fp
        } else if (tok !== "" && trustUnsigned !== false) {
            extra.preview_token = tok
            extra.trust_unsigned = true
        }
        var trimmedPem = String(pem === null || pem === undefined ? "" : pem).replace(/^\s+|\s+$/g, "")
        if (trimmedPem !== "") extra.pem = trimmedPem
        return app.sendRequest("source_add", "", undefined, -1, extra)
    }

    function openSourceReapproval(repo) {
        if (!repo || typeof repo !== "object" || !app.daemonOnline) return false
        if (app.topModal() !== "") return false
        if (app.sourceNeedsUnsignedApproval(repo) !== true) return false
        app.addSourceOpen = true
        app.sourcePreview = null
        app.previewInvalidation = ""
        if (typeof addSourceSheet !== "undefined" && addSourceSheet) {
            addSourceSheet.errorMessage = ""
            addSourceSheet.invalidationMessage = ""
            if (repo.url !== undefined && repo.url !== null) addSourceSheet.urlText = String(repo.url)
        }
        app.pushModal("addSource")
        return app.requestSourcePreview(String(repo.url || ""), "")
    }

    function reapproveSource(repo) {
        return app.openSourceReapproval(repo)
    }

    function clearSourcePreview() {
        app.sourcePreview = null
        app.previewInvalidation = ""
        if (typeof addSourceSheet !== "undefined" && addSourceSheet) {
            addSourceSheet.errorMessage = ""
            addSourceSheet.invalidationMessage = ""
        }
    }

    function requestPlan(operation, pkgId, sourceId) {
        var extra = { operation: operation }
        if (operation === "update_all") extra.include_self = app.canSelfUpdateInPlace()
        else {
            if (pkgId) extra.pkg = pkgId
            if (sourceId) extra.source_id = sourceId
        }
        return app.sendRequest("plan", pkgId || "", undefined, -1, extra)
    }

    function approvePlan() {
        if (!app.pendingPlan || app.pendingPlan.stale === true || app.pendingPlan.blocked === true) return false
        var plan = app.pendingPlan
        // Manager-only update: there is no package graph to apply; queue the
        // separate core update after explicit approval.
        if (plan.operation === "update_all" && plan.include_self === true &&
                (!plan.steps || plan.steps.length === 0)) {
            app.pendingPlan = null
            if (app.topModal() === "plan") app.popModal("plan")
            if (app.canSelfUpdateInPlace())
                return app.sendQuickAction("enqueue", { job_action: "self_update", package: "", source_id: "" })
            return false
        }
        if (!plan.token) return false
        return app.sendRequest("apply_plan", "", undefined, -1, { plan_token: plan.token })
    }

    function replanPending() {
        if (!app.pendingPlan || !app.pendingPlan.operation) return false
        return app.requestPlan(app.pendingPlan.operation, app.pendingPlan.pkg || "", app.pendingPlan.source_id || "")
    }

    function resetDetailsText() {
        var pending = app.pendingReset
        if (!pending || !pending.data || typeof pending.data !== "object") return ""
        var data = pending.data
        var parts = []
        var removed = []
        var incompatible = []
        if (data.removed && typeof data.removed !== "string" && data.removed.length !== undefined) {
            for (var i = 0; i < data.removed.length; i++) removed.push(String(data.removed[i]))
        } else if (typeof data.removed === "string" && data.removed !== "") {
            removed.push(data.removed)
        }
        if (data.incompatible && typeof data.incompatible !== "string" && data.incompatible.length !== undefined) {
            for (var j = 0; j < data.incompatible.length; j++) incompatible.push(String(data.incompatible[j]))
        } else if (typeof data.incompatible === "string" && data.incompatible !== "") {
            incompatible.push(data.incompatible)
        }
        if (removed.length) parts.push("Removed settings: " + removed.join(", "))
        if (incompatible.length) parts.push("Incompatible settings: " + incompatible.join(", "))
        return parts.join("\n")
    }

    function confirmResetApply() {
        var pending = app.pendingReset
        if (!pending) return false
        var extra = { approve_reset: true }
        if (pending.data && pending.data.confirmation_token !== undefined)
            extra.confirmation_token = pending.data.confirmation_token
        var ok = app.sendRequest("set_config", pending.pkgId, pending.values, pending.revision, extra)
        if (ok) {
            app.confirmOpen = false
            app.popModal("confirm")
            if (typeof settingsView !== "undefined" && settingsView) settingsView.feedback = "Applying settings..."
        }
        return ok
    }

    function rejectReset() {
        app.pendingReset = null
        app.closeConfirm()
    }

    function cloneObject(source) {
        var copy = {}
        if (!source) return copy
        for (var k in source) if (Object.prototype.hasOwnProperty.call(source, k)) copy[k] = source[k]
        return copy
    }

    function pendingResultFor(parsed, id) {
        if (!parsed) return null
        var fresh = parsed.last_result
        if (fresh && typeof fresh === "object" && fresh.id === id) return fresh
        var legacy = parsed.last_request
        if (legacy && typeof legacy === "object" && legacy.id === id) return legacy
        return null
    }

    function unsolicitedResultFor(parsed) {
        if (!parsed) return null
        if (parsed.last_result && typeof parsed.last_result === "object") return parsed.last_result
        if (parsed.last_request && typeof parsed.last_request === "object") return parsed.last_request
        return null
    }

    function resultMessage(result, parsed) {
        if (!result) return (parsed && parsed.last_status) ? String(parsed.last_status) : "Request failed."
        var code = result.code ? String(result.code) : ""
        if (code && typeof Theme !== "undefined" && Theme && Theme.describeResult)
            return Theme.describeResult(result)
        var msg = result.message || result.error || result.msg || ""
        if (msg) return String(msg)
        if (code) return code
        return (parsed && parsed.last_status) ? String(parsed.last_status) : "Request failed."
    }

    function formatResultData(data) {
        if (!data || typeof data !== "object") return ""
        var parts = []
        if (data.blocking_id) parts.push("Blocking package: " + String(data.blocking_id))
        else if (data.blocking) parts.push("Blocking package: " + String(data.blocking))
        if (data.required !== undefined && data.required !== null && data.required !== "") {
            var req = (data.required && data.required.length !== undefined && typeof data.required !== "string") ? data.required.join(", ") : String(data.required)
            parts.push("Required: " + req)
        }
        if (data.available !== undefined && data.available !== null && data.available !== "") {
            var avail = (data.available && data.available.length !== undefined && typeof data.available !== "string") ? data.available.join(", ") : String(data.available)
            parts.push("Available: " + avail)
        }
        if (data.remedy) parts.push("Remedy: " + String(data.remedy))
        if (data.cycle) {
            var cyc = (data.cycle && data.cycle.length !== undefined && typeof data.cycle !== "string") ? data.cycle.join(" -> ") : String(data.cycle)
            parts.push("Cycle: " + cyc)
        }
        if (data.rescue_steps && data.rescue_steps.length !== undefined) {
            var steps = []
            for (var i = 0; i < data.rescue_steps.length; i++) steps.push(String(data.rescue_steps[i]))
            if (steps.length) parts.push("Rescue steps: " + steps.join("; "))
        }
        if (data.quarantined && data.quarantined.length !== undefined) {
            var q = (typeof data.quarantined === "string") ? data.quarantined : data.quarantined.join(", ")
            parts.push("Quarantined: " + q)
        }
        if (data.detail) parts.push(String(data.detail))
        return parts.join("\n")
    }

    function handlePendingResult(result, parsed) {
        var ok = result.ok === true
        var donePkg = app.pendingPackageId
        var doneAct = app.pendingAction
        var doneRev = app.pendingSettingsRev
        var doneSourceId = app.pendingSourceId
        var doneOperation = app.pendingOperation
        var doneValues = app.pendingValues
        var doneIncludeSelf = app.pendingIncludeSelf === true
        var code = result.code ? String(result.code) : ""
        var message = app.resultMessage(result, parsed)
        var data = (result.data && typeof result.data === "object") ? result.data : {}
        app.clearPending()
        app.syncOpenSheets(doneAct === "set_config" && ok, donePkg, doneRev)
        if (ok) {
            if (doneAct === "source_preview") {
                app.sourcePreview = data
                app.previewInvalidation = ""
                if (typeof addSourceSheet !== "undefined" && addSourceSheet) {
                    addSourceSheet.errorMessage = ""
                    addSourceSheet.invalidationMessage = ""
                }
                app.lastError = ""
            } else if (doneAct === "source_add") {
                app.sourcePreview = null
                if (typeof addSourceSheet !== "undefined" && addSourceSheet) {
                    addSourceSheet.errorMessage = ""
                    addSourceSheet.invalidationMessage = ""
                }
                app.addSourceOpen = false
                if (app.topModal() === "addSource") app.popModal("addSource")
                app.lastError = ""
                app.feedbackFor(donePkg, "Done.")
            } else if (doneAct === "fetch_directory") {
                var listed = data.sources
                if (!listed && result && result.sources && typeof result.sources.length === "number") listed = result.sources
                if (!listed && data.directory && typeof data.directory.length === "number") listed = data.directory
                app.directorySources = (listed && typeof listed.length === "number") ? listed : []
                app.directoryLoading = false
                app.directoryError = ""
                app.lastError = ""
            } else if (doneAct === "plan") {
                var managerInfo = (app.selfUpdateInfo && app.selfUpdateInfo.version) ? app.selfUpdateInfo :
                    ((app.stateData && app.stateData.self_update) ? app.stateData.self_update : {})
                app.pendingPlan = {
                    operation: doneOperation,
                    pkg: donePkg,
                    source_id: doneSourceId,
                    token: String(data.plan_token || ""),
                    steps: (data.steps && data.steps.length !== undefined) ? data.steps : [],
                    requires_reboot: data.requires_reboot === true,
                    warnings: (data.warnings && data.warnings.length !== undefined) ? data.warnings : [],
                    include_self: doneIncludeSelf,
                    manager_to: (doneIncludeSelf && managerInfo.version) ? String(managerInfo.version) : "",
                    stale: false,
                    blocked: false,
                    errorCode: "",
                    errorMessage: "",
                    detailsText: ""
                }
                app.openPlanApproval(app.pendingPlan)
                app.lastError = ""
            } else if (doneAct === "apply_plan") {
                var queueCoreUpdate = !!(app.pendingPlan && app.pendingPlan.include_self === true && app.canSelfUpdateInPlace())
                if (app.pendingPlan && app.pendingPlan.requires_reboot === true) app.localPendingReboot = true
                if (data.requires_reboot === true) app.localPendingReboot = true
                app.pendingPlan = null
                if (app.topModal() === "plan") app.popModal("plan")
                app.lastError = ""
                app.feedbackFor(donePkg, "Changes applied.")
                if (queueCoreUpdate) app.sendQuickAction("enqueue", { job_action: "self_update", package: "", source_id: "" })
            } else if (doneAct === "set_config") {
                app.pendingReset = null
                if (app.confirmOpen) {
                    app.confirmOpen = false
                    if (app.topModal() === "confirm") app.popModal("confirm")
                }
                app.lastError = ""
                app.feedbackFor(donePkg, "Settings applied.")
            } else {
                app.lastError = ""
                app.feedbackFor(donePkg, "Done.")
            }
        } else {
            if (doneAct === "source_preview") {
                app.sourcePreview = null
                if (typeof addSourceSheet !== "undefined" && addSourceSheet) addSourceSheet.errorMessage = message
                app.lastError = message
            } else if (doneAct === "source_add") {
                if (code === "key_changed" || code === "bad_signature" || code === "unsigned") app.sourcePreview = null
                if (typeof addSourceSheet !== "undefined" && addSourceSheet) addSourceSheet.errorMessage = message
                app.lastError = message
            } else if (doneAct === "fetch_directory") {
                app.directoryLoading = false
                app.directoryError = message
                app.lastError = ""
            } else if (doneAct === "plan") {
                app.pendingPlan = {
                    operation: doneOperation,
                    pkg: donePkg,
                    source_id: doneSourceId,
                    token: "",
                    steps: [],
                    requires_reboot: false,
                    warnings: [],
                    stale: false,
                    blocked: true,
                    errorCode: code,
                    errorMessage: message,
                    detailsText: app.formatResultData(data)
                }
                app.openPlanApproval(app.pendingPlan)
                app.lastError = message
            } else if (doneAct === "apply_plan") {
                if (!app.pendingPlan) {
                    app.pendingPlan = {
                        operation: doneOperation, pkg: donePkg, source_id: doneSourceId,
                        token: "", steps: [], requires_reboot: false, warnings: []
                    }
                }
                var failedPlan = app.cloneObject(app.pendingPlan)
                failedPlan.stale = true
                failedPlan.errorCode = code || "apply_failed"
                failedPlan.errorMessage = message
                failedPlan.detailsText = app.formatResultData(data)
                app.pendingPlan = failedPlan
                app.lastError = message
            } else if (doneAct === "set_config" && code === "confirmation_required") {
                app.pendingReset = {
                    pkgId: donePkg, values: doneValues, revision: doneRev,
                    message: message, code: code, data: data
                }
                app.openConfirm()
                app.lastError = message
                app.feedbackFor(donePkg, "Confirm settings reset.")
            } else if ((doneAct === "install" || doneAct === "update" || doneAct === "enable" ||
                        doneAct === "disable" || doneAct === "uninstall") && code === "confirmation_required") {
                app.lastErrorReqId = result.id || app.lastErrorReqId
                app.lastError = message
                app.requestPlan(doneAct, donePkg, doneSourceId)
            } else {
                app.lastErrorReqId = result.id || app.lastErrorReqId
                app.lastError = message
                app.feedbackFor(donePkg, "Error: " + message)
            }
        }
    }

    function acceptState(parsed) {
        app.pollFailures = 0
        var now = Date.now()
        var heartbeatAdvanced = false
        if (typeof parsed.heartbeat_ts === "number" && parsed.heartbeat_ts > 0 &&
                parsed.heartbeat_ts !== app.lastHeartbeat) {
            app.lastHeartbeat = parsed.heartbeat_ts
            app.lastHeartbeatAt = now
            heartbeatAdvanced = true
        }
        app.daemonOnline = !!(parsed.daemon_alive && (app.lastHeartbeat <= 0 ||
                               (now >= app.lastHeartbeatAt && now - app.lastHeartbeatAt < 25000)))
        if (parsed.online === true && !app.wasOnline) {
            app.requestedIcons = {}
        }
        app.wasOnline = !!parsed.online
        app.stateData = parsed
        app.refreshCatalogModel()
        app.invalidatePreviewIfChanged(parsed)
        if (app.pendingQuickId && parsed.last_ack_id === app.pendingQuickId) {
            app.pendingQuickId = ""
            app.pendingQuickAction = ""
        }
        if (!parsed.update_prompt || !parsed.update_prompt.pending) {
            app.localPromptDismissed = false
        }
        var daemonBusy = !!(parsed.busy || parsed.busy_pkg)
        if (app.pendingRequestId !== "") {
            var ackId = parsed.last_ack_id !== undefined && parsed.last_ack_id !== null ? String(parsed.last_ack_id) : ""
            var lastReqId = (parsed.last_request && parsed.last_request.id !== undefined && parsed.last_request.id !== null)
                ? String(parsed.last_request.id) : ""
            var lastResId = (parsed.last_result && parsed.last_result.id !== undefined && parsed.last_result.id !== null)
                ? String(parsed.last_result.id) : ""
            var acked = daemonBusy || ackId === app.pendingRequestId || lastReqId === app.pendingRequestId ||
                lastResId === app.pendingRequestId
            if (acked && !app.pendingAcked) {
                app.pendingAcked = true
                if (!app.pendingStartedAt) app.pendingStartedAt = now
                app.pendingLastProgressAt = now
                ackTimeout.stop()
                execTimeout.restart()
            } else if (app.pendingAcked) {
                var prog = (parsed.active_job && typeof parsed.active_job === "object") ? parsed.active_job
                    : ((parsed.progress && typeof parsed.progress === "object") ? parsed.progress : null)
                var progElapsed = (prog && typeof prog.elapsed_s === "number") ? prog.elapsed_s : -1
                var progStep = (prog && typeof prog.step_index === "number") ? prog.step_index : -1
                var progressAdvanced = false
                var prevElapsed = (typeof app.lastProgressElapsed === "number") ? app.lastProgressElapsed : -1
                var prevStep = (typeof app.lastProgressStep === "number") ? app.lastProgressStep : -1
                if (progElapsed >= 0 && progElapsed > prevElapsed) {
                    app.lastProgressElapsed = progElapsed
                    progressAdvanced = true
                }
                if (progStep >= 0 && progStep > prevStep) {
                    app.lastProgressStep = progStep
                    progressAdvanced = true
                }
                var maxCap = app.execMaxTimeoutMs > 0 ? app.execMaxTimeoutMs : 600000
                var startedAt = app.pendingStartedAt > 0 ? app.pendingStartedAt : now
                if (now - startedAt < maxCap && (progressAdvanced || (daemonBusy && heartbeatAdvanced))) {
                    app.pendingLastProgressAt = now
                    execTimeout.restart()
                }
            }
            var pendingResult = app.pendingResultFor(parsed, app.pendingRequestId)
            if (daemonBusy || !pendingResult || pendingResult.id !== app.pendingRequestId) return
            app.handlePendingResult(pendingResult, parsed)
        } else {
            app.busyGlobal = daemonBusy
            if (!daemonBusy) {
                app.syncOpenSheets(false, "", -1)
                var result = app.unsolicitedResultFor(parsed)
                if (result && result.ok === false && result.id !== app.lastErrorReqId) {
                    app.lastErrorReqId = result.id
                    app.lastError = app.resultMessage(result, parsed)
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
        var now = Date.now()
        if (app.pollInFlight) {
            // Do not let a slow read starve every newer poll by superseding it.
            if (app.pollStartedAt > 0 && now - app.pollStartedAt < 10000) return
        }
        app.pollInFlight = true
        app.pollStartedAt = now
        var sequence = ++app.pollSequence
        var r = new XMLHttpRequest()
        r.onreadystatechange = function() {
            if (r.readyState !== XMLHttpRequest.DONE) return
            if (sequence !== app.pollSequence) return
            app.pollInFlight = false
            app.pollStartedAt = 0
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
            if (sequence === app.pollSequence) {
                app.pollInFlight = false
                app.pollStartedAt = 0
            }
            app.pollFailed()
        }
    }

    function sendQuickAction(action, payload) {
        if (!app.daemonOnline) return false
        var payloadSig = payload ? JSON.stringify(payload) : ""
        if (app.pendingQuickId !== "" && app.pendingQuickAction === action + ":" + payloadSig) return false
        app.quickSeq = (app.quickSeq || 0) + 1
        var rid = "q-" + String(Date.now()) + "-" + String(app.quickSeq)
        var request = { id: rid, action: action }
        if (payload) {
            for (var k in payload) {
                if (payload.hasOwnProperty(k)) request[k] = payload[k]
            }
        }
        app.pendingQuickId = rid
        app.pendingQuickAction = action + ":" + payloadSig
        var r = new XMLHttpRequest()
        r.onreadystatechange = function() {
            if (r.readyState !== XMLHttpRequest.DONE) return
            if (r.status && (r.status < 200 || r.status >= 300)) {
                if (app.pendingQuickId === rid) {
                    app.pendingQuickId = ""
                    app.pendingQuickAction = ""
                }
                app.lastError = "Could not send request."
            } else {
                quickPoll.restart()
                if (typeof quickTimeout !== "undefined" && quickTimeout) quickTimeout.restart()
            }
        }
        try {
            r.open("PUT", "file:///tmp/nactopus/req")
            r.send(JSON.stringify(request) + "\n")
        } catch (e) {
            if (app.pendingQuickId === rid) {
                app.pendingQuickId = ""
                app.pendingQuickAction = ""
            }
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

    // Legacy queue helpers stay available for compatibility tests and older snapshots.
    function legacyQueueInstall(pkg) { return app.enqueueJob("install", pkg.id, pkg.source_id || "") }
    function legacyQueueUpdate(pkg) { return app.enqueueJob("update", pkg.id, pkg.source_id || "") }
    function legacyQueueUninstall(pkg) { return app.enqueueJob("uninstall", pkg.id, pkg.source_id || "") }

    function sourceDetailLine(repo) {
        if (!repo) return ""
        var parts = []
        if (app.isSelfUpdateSource(repo)) {
            if (repo.enabled === false) parts.push("Disabled — store self-updates are paused")
            else if (app.isSelfUpdateCalmStatus(repo)) parts.push("No update published yet")
            else if (app.sourceIsSynced(repo)) parts.push("Store self-updates are current")
            else parts.push("Store self-updates are checked when you refresh")
            if (repo.url) parts.push(String(repo.url))
            return parts.join("  ·  ")
        }
        if (repo.stale === true) parts.push("STALE CACHE — excluded from installs and updates; refresh to retry")
        if (repo.error_code || repo.error) {
            var err = "Error"
            if (repo.error_code) err += " " + String(repo.error_code)
            if (repo.http_status !== undefined && repo.http_status !== null && repo.http_status !== "") err += " (HTTP " + String(repo.http_status) + ")"
            if (repo.error) err += " — " + String(repo.error)
            parts.push(err)
        }
        if ((repo.package_count || 0) === 0 && (repo.status === "never" || !repo.status))
            parts.push("No cached catalog — refresh while online")
        if (!repo.error_code && !repo.error && (repo.key_changed === true ||
            String(repo.signature_status || "").toLowerCase() === "invalid"))
            parts.push("Signature verification failed — source is untrusted")
        if (repo.official === false) {
            if (app.sourceTrustedUnsigned(repo))
                parts.push("Unsigned source trusted — packages can run privileged code")
            else if (app.sourceNeedsUnsignedApproval(repo))
                parts.push("Unsigned source — reapprove to allow installs")
        }
        if (repo.url) parts.push(String(repo.url))
        return parts.join("  ·  ")
    }

    function sendRequest(action, pkgId, values, settingsRev, extra) {
        if (!app.daemonOnline || app.busyGlobal || app.pendingRequestId !== "") return false
        app.requestSeq = (app.requestSeq || 0) + 1
        var rid = "r-" + String(Date.now()) + "-" + String(app.requestSeq)
        var request
        var extraSource = (extra && extra.source_id !== undefined) ? String(extra.source_id) : ""
        var extraOperation = (extra && extra.operation !== undefined) ? String(extra.operation) : ""
        if (action === "source_preview") {
            request = { id: rid, action: action, url: extra && extra.url !== undefined ? String(extra.url) : "" }
            if (extra && extra.pem !== undefined && String(extra.pem) !== "") request.pem = String(extra.pem)
        } else if (action === "fetch_directory") {
            request = { id: rid, action: action }
        } else if (action === "source_add") {
            request = { id: rid, action: action }
            if (extra) {
                if (extra.url !== undefined) request.url = extra.url
                if (extra.name !== undefined) request.name = extra.name
                if (extra.preview_token !== undefined) request.preview_token = extra.preview_token
                if (extra.fingerprint !== undefined) request.fingerprint = extra.fingerprint
                if (extra.trust_unsigned === true) request.trust_unsigned = true
                if (extra.pem !== undefined && String(extra.pem) !== "") request.pem = String(extra.pem)
            }
        } else if (action === "plan") {
            request = { id: rid, action: "plan", operation: extraOperation }
            if (extraOperation !== "update_all") {
                var planPkg = (extra && extra.pkg !== undefined) ? extra.pkg : pkgId
                if (planPkg) request.pkg = String(planPkg)
                if (extraSource !== "") request.source_id = extraSource
            }
            if (extraOperation === "update_all") request.include_self = !!(extra && extra.include_self === true)
        } else if (action === "apply_plan") {
            request = { id: rid, action: "apply_plan",
                        plan_token: (extra && extra.plan_token !== undefined) ? extra.plan_token : "" }
        } else {
            request = { id: rid, action: action, package: pkgId || "" }
            if (extra) {
                if (extra.source_id !== undefined) request.source_id = extra.source_id
                if (extra.url !== undefined) request.url = extra.url
                if (extra.name !== undefined) request.name = extra.name
                if (extra.preview_token !== undefined) request.preview_token = extra.preview_token
                if (extra.fingerprint !== undefined) request.fingerprint = extra.fingerprint
                if (extra.trust_unsigned === true) request.trust_unsigned = true
                if (extra.pem !== undefined && String(extra.pem) !== "") request.pem = String(extra.pem)
                if (extra.approve_reset === true) request.approve_reset = true
                if (extra.confirmation_token !== undefined) request.confirmation_token = extra.confirmation_token
            }
            if (action === "set_config") request.values = values
        }
        if ((action === "source_add" || action === "source_preview") && typeof addSourceSheet !== "undefined" && addSourceSheet)
            addSourceSheet.errorMessage = ""
        app.lastError = ""
        app.pendingRequestId = rid
        app.pendingPackageId = request.pkg !== undefined ? String(request.pkg) : (pkgId || "")
        app.pendingSourceId = request.source_id !== undefined ? String(request.source_id) : extraSource
        app.pendingOperation = extraOperation
        app.pendingValues = action === "set_config" ? values : null
        app.pendingIncludeSelf = action === "plan" && request.include_self === true
        app.pendingAction = action
        app.pendingSettingsRev = action === "set_config" ? settingsRev : -1
        app.pendingAcked = false
        app.pendingStartedAt = Date.now()
        app.pendingLastProgressAt = app.pendingStartedAt
        app.lastProgressElapsed = -1
        app.lastProgressStep = -1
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

    Item { id: focusAnchor; focus: true; width: 1; height: 1 }

    // Unload cleanly after 2 minutes behind another NAC screen
    Timer { interval: 120000; running: !app.shown && !app.pendingRequestId && !app.embedded; onTriggered: app.closeRequested() }
    Timer { interval: 2500; repeat: true; running: app.shown || app.pendingRequestId !== ""; onTriggered: app.pollState() }
    Timer { id: quickPoll; interval: 450; repeat: false; onTriggered: app.pollState() }
    Timer {
        id: quickTimeout
        interval: 8000
        onTriggered: if (app.pendingQuickId !== "") { app.pendingQuickId = ""; app.pendingQuickAction = "" }
    }
    Timer {
        id: ackTimeout
        interval: 15000
        onTriggered: if (app.pendingRequestId !== "" && !app.pendingAcked &&
                         !app.stateData.busy && !app.stateData.busy_pkg)
                         app.failPending("Daemon did not acknowledge request within 15s.")
    }
    Timer {
        id: execTimeout
        interval: app.execIdleTimeoutMs
        onTriggered: app.handleExecTimeout()
    }

    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", "#000000") }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }            // touches do not reach the page below

    readonly property var tabs: ["store", "manage", "sources", "settings"]
    readonly property var categories: ["All", "App", "Interface", "Audio", "Camera", "Utility"]
    readonly property bool canEdit: daemonOnline && !busyGlobal
    readonly property var rescueInfo: stateData.rescue || ({})
    readonly property var device: stateData.device || ({})
    readonly property var displaySources: app.buildDisplaySources()
    readonly property var officialSource: app.findOfficialSource()
    readonly property string storagePolicyText: stateData.nand_minimal !== false ? "Minimal storage use — no local logs or backups" : "Standard storage"

    Item {
        id: header
        width: parent.width
        height: Theme.ambiance(Style, "fcb_header_height", Theme.px(88, app.u))
        BackButton {
            id: back
            visible: !app.embedded
            width: ScreenInfo.dpiPx(80); height: parent.height
            onClicked: app.handleBack()
            VerticalSeparator { anchors.right: parent.right; visible: !back.pressed }
        }
        NacChoice {
            id: headerTabs
            x: back.visible ? back.width : 0
            height: parent.height
            wide: Math.max(0, (headerActions.x - x) / 4)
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
                text: !app.daemonOnline || !app.isOnline ? "OFFLINE" : app.pendingReboot ? "REBOOT REQUIRED" : ""
            }
            LabelButton {
                property int updates: app.updateCount()
                visible: updates > 0 || app.activeTab === "store" || app.activeTab === "sources"
                width: updates ? 280 * u : 200 * u; height: parent.height
                enabled: app.canEdit
                text: updates ? "Update All (" + updates + ")" : "Refresh"
                onClicked: if (updates) app.requestPlan("update_all", "", ""); else app.sendRequest("sync", "")
            }
        }
        Rectangle {
            id: headerLineLeft
            visible: back.visible
            y: headerTabs.height - 16 * app.u
            width: headerTabs.x
            height: Math.max(1, 3 * app.u)
            color: Theme.ambiance(Style, "global_toggle_color_up", "#475569")
        }
        Rectangle {
            id: headerLineRight
            visible: headerActions.width > 0
            x: headerTabs.x + headerTabs.width
            y: headerTabs.height - 16 * app.u
            width: Math.max(0, parent.width - x)
            height: Math.max(1, 3 * app.u)
            color: Theme.ambiance(Style, "global_toggle_color_up", "#475569")
        }
    }

    Item {
        id: statusBar
        anchors.top: header.bottom
        width: parent.width
        visible: !!app.activeJobInfo || app.queueList.length > 0 || app.lastError !== "" || !app.daemonOnline || app.pendingReboot
        height: visible ? 64 * u : 0
        NacText {
            anchors { left: parent.left; leftMargin: 24 * u; right: clearButton.left; verticalCenter: parent.verticalCenter }
            color: app.lastError || !app.daemonOnline || app.pendingReboot ? Theme.ambiance(Style, "color_orange", "#F59E0B") : Theme.ambiance(Style, "color_info", "#A8B5C2")
            text: app.lastError || (!app.daemonOnline ? "Waiting for Nactopus daemon" :
                  (app.activeJobInfo ? app.activeProgressText() : "") +
                  (app.queueList.length ? "  ·  Queued " + app.queueList.length : "") +
                  (app.pendingReboot ? ((app.activeJobInfo || app.queueList.length) ? "  ·  " : "") +
                   "REBOOT REQUIRED — Restart the head unit to finish pending changes." : ""))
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
        height: app.activeTab === "settings" ? 0 : app.activeTab === "manage" ? 64 * u : 76 * u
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
                onClicked: app.openSearch()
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
            anchors { left: parent.left; leftMargin: 24 * u; verticalCenter: parent.verticalCenter }
            color: Theme.ambiance(Style, "color_orange", "#F59E0B")
            text: "Safe mode — tweaks disabled"
        }
        Row {
            visible: app.activeTab === "manage"
            anchors.right: parent.right
            height: parent.height
            LabelButton {
                width: 240 * u; height: parent.height
                text: "My Apps"
                enabled: app.daemonOnline && !app.tweaksDisabled
                onClicked: app.openMyApps()
            }
        }
        Row {
            visible: app.activeTab === "sources"
            height: parent.height
            enabled: app.canEdit
            LabelButton { width: 250 * u; height: parent.height; text: "Refresh All"; onClicked: app.sendRequest("sync", "") }
            LabelButton { width: 200 * u; height: parent.height; text: "Discover"; onClicked: app.openDiscoverSources() }
            LabelButton { width: 250 * u; height: parent.height; text: "Add Source"; onClicked: app.openAddSource() }
        }
        Item {
            id: sourceSyncSummaryButton
            visible: app.activeTab === "sources"
            anchors { right: parent.right; rightMargin: 24 * u; top: parent.top; bottom: parent.bottom }
            width: Math.max(0, Math.min(tools.width - 668 * u, Math.max(200 * u, summaryText.implicitWidth + 40 * u)))
            property var summaryCounts: app.summarizeSources(app.displaySources)
            MouseArea {
                id: summaryTouch
                anchors.fill: parent
                onClicked: app.openSourceSync()
                Rectangle {
                    anchors.fill: parent
                    visible: summaryTouch.pressed
                    color: Theme.ambiance(Style, "global_button_background_color_down", "#1E3A5F")
                }
            }
            NacText {
                id: summaryText
                anchors { right: parent.right; rightMargin: 12 * u; verticalCenter: parent.verticalCenter }
                width: Math.min(implicitWidth, parent.width - 24 * u)
                size: 24 * u
                color: sourceSyncSummaryButton.summaryCounts.failed > 0 ?
                       Theme.ambiance(Style, "color_orange", "#F59E0B") :
                       Theme.ambiance(Style, "color_info", "#A8B5C2")
                text: app.sourceSyncSummaryText(app.displaySources) + "  ›"
            }
        }
        Rectangle {
            visible: app.activeTab === "sources"
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: 1
            color: Theme.ambiance(Style, "color_3", "#334155")
        }
    }

    Quick.ListView {
        id: items
        visible: app.activeTab !== "settings"
        anchors { top: tools.bottom; bottom: parent.bottom; left: parent.left; right: parent.right; leftMargin: 24 * u; rightMargin: bar.needed ? bar.width : 24 * u }
        clip: true
        boundsBehavior: Quick.Flickable.StopAtBounds
        property real line: height / 5
        model: app.activeTab === "store" ? app.filteredCatalogModel : app.activeTab === "manage" ? app.installedList.length :
               app.activeTab === "sources" ? app.displaySources.length : 0
        delegate: app.activeTab === "sources" ? repoDelegate : packageDelegate
        NacText {
            anchors.centerIn: parent
            visible: !items.count
            width: parent.width * 0.8
            horizontalAlignment: Text.AlignHCenter
            color: Theme.ambiance(Style, "color_info", "#A8B5C2")
            text: app.activeTab === "manage" ? "No packages installed — browse the Store to install apps and utilities." :
                  app.activeTab === "sources" ? (app.isOnline ? "No sources configured. Add a source or refresh the official source." : "Offline — no cached source catalog yet. Refresh while online.") :
                  app.activeTab === "settings" ? "" :
                  (!app.isOnline && app.catalogList.length === 0 ? "Offline — connect Wi-Fi or hotspot to browse the Store" :
                   (app.searchQuery ? "No packages match your search" : "No matching packages"))
        }
    }
    NacScroller {
        id: bar
        visible: app.activeTab !== "settings" && bar.needed
        list: items
        line: items.line
        anchors { top: items.top; bottom: items.bottom; right: parent.right }
        width: 110 * u
    }
    SettingsView {
        id: settingsPanel
        visible: app.activeTab === "settings"
        anchors { top: tools.bottom; bottom: parent.bottom; left: parent.left; right: parent.right }
        u: app.u
        stateData: app.stateData
        deviceInfo: app.device
        rescueInfo: app.rescueInfo
        officialSource: app.officialSource
        selfUpdateInfo: app.selfUpdateInfo
        sourcesList: app.displaySources
        mediaCache: app.mediaCacheMap
        activeJob: app.activeJobInfo
        queueList: app.queueList
        storagePolicyText: app.storagePolicyText
        daemonOnline: app.daemonOnline
        isOnline: app.isOnline
        canEdit: app.canEdit
        busy: app.busyGlobal
        tweaksDisabled: app.tweaksDisabled
        pendingReboot: app.pendingReboot
        actionableSelfUpdate: app.actionableSelfUpdate
        reinstallRequired: app.reinstallRequired
        onCheckUpdateRequested: app.sendRequest("check_self_update", "")
        onSelfUpdateRequested: app.enqueueJob("self_update", "", "")
        onReinstallDetailsRequested: app.openReinstall()
        onSyncRequested: app.sendRequest("sync", "")
        onClearMediaRequested: app.sendQuickAction("clear_media", {})
        onClearQueueRequested: app.sendQuickAction("queue_cancel", { package: "", job_id: "" })
    }
    Component {
        id: packageDelegate
        PackageCard {
            width: items.width; height: items.line
            u: app.u
            pkg: (app.activeTab === "manage" ? app.installedList[index] : (modelData && typeof modelData === "object" ? modelData : null)) || ({})
            mode: app.activeTab === "manage" ? "manage" : "store"
            property var job: app.jobForPackage(pkg ? pkg.id : "", pkg ? pkg.source_id : "")
            jobState: job.state
            jobPercent: job.percent
            jobPhase: job.phase
            compatible: !!pkg.example || app.isPackageCompatible(pkg)
            mediaCache: app.mediaCacheMap
            deviceInfo: app.device
            daemonOnline: app.daemonOnline
            busy: app.busyGlobal
            onClicked: app.openDetail(pkg)
            onConfigureRequested: app.openSettings(pkg)
            onToggleEnabled: app.requestPlan(enabled ? "enable" : "disable", pkgId, pkg.source_id || "")
        }
    }
    Component {
        id: repoDelegate
        Item {
            id: repoRow
            width: items.width; height: items.line
            property var repo: app.displaySources[index] || ({})
            property bool rowFailed: app.sourceIsFailed(repoRow.repo)
            Column {
                anchors { left: parent.left; right: repoControls.left; rightMargin: Math.round(16 * u); verticalCenter: parent.verticalCenter }
                spacing: Math.round(2 * u)
                Item {
                    id: titleRow
                    width: parent.width
                    height: Math.round(36 * u)
                    property string badgeKind: app.sourceBadgeKind(repoRow.repo, app.displaySources)
                    property string badgeAsset: app.sourceBadgeAsset(repoRow.repo, app.displaySources)
                    NacText {
                        id: repoTitle
                        anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                        width: Math.min(implicitWidth, parent.width - (verifiedBadge.visible ? verifiedBadge.width + Math.round(10 * u) : 0))
                        size: 30 * u
                        text: repoRow.repo.name || repoRow.repo.id || ""
                    }
                    Image {
                        id: verifiedBadge
                        anchors { left: repoTitle.right; leftMargin: Math.round(10 * u); verticalCenter: parent.verticalCenter }
                        width: visible ? Math.round(28 * u) : 0
                        height: width
                        visible: titleRow.badgeKind !== "" && titleRow.badgeAsset !== ""
                        source: titleRow.badgeAsset
                        fillMode: Image.PreserveAspectFit
                        smooth: true
                    }
                }
                NacText {
                    width: parent.width; size: 22 * u
                    color: repoRow.rowFailed ? Theme.ambiance(Style, "color_orange", "#F59E0B") : Theme.ambiance(Style, "color_info", "#A8B5C2")
                    text: app.sourceRowMetaLine(repoRow.repo, app.displaySources)
                }
                NacText {
                    width: parent.width; size: 22 * u
                    visible: text !== ""
                    color: repoRow.rowFailed ? Theme.ambiance(Style, "color_orange", "#F59E0B") : Theme.ambiance(Style, "color_info", "#A8B5C2")
                    text: app.sourceDetailLine(repoRow.repo)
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
                    visible: repoRow.repo.removable !== false && repoRow.repo.id !== "nactopus"
                    width: 180 * u; height: items.line; text: "Remove"
                    onClicked: app.sendRequest("source_remove", "", undefined, -1, { source_id: repoRow.repo.id })
                }
                // Reapproval entry point for existing unsigned third-party feeds.
                LabelButton {
                    visible: app.sourceNeedsUnsignedApproval(repoRow.repo)
                    width: 200 * u; height: items.line; text: "Reapprove"
                    onClicked: app.openSourceReapproval(repoRow.repo)
                }
            }
            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.ambiance(Style, "color_3", "#334155") }
        }
    }


    DiscoverSourcesSheet {
        id: discoverSourcesSheet
        anchors.fill: parent
        open: app.discoverOpen
        visible: app.discoverOpen
        directorySources: app.directorySources
        installedSources: app.displaySources
        loading: app.directoryLoading
        errorText: app.directoryError
        canEdit: app.canEdit
        u: app.u
        onRefreshRequested: app.loadDirectory()
        onAddSourceSelected: app.addDiscoveredSource(url)
        onCloseRequested: app.closeDiscoverSources()
    }

    AddSourceSheet {
        id: addSourceSheet
        open: app.addSourceOpen
        busy: app.busyGlobal
        daemonOnline: app.daemonOnline
        isOnline: app.isOnline
        previewData: app.sourcePreview
        u: app.u
        onCloseRequested: app.closeAddSource()
        onPreviewRequested: app.requestSourcePreview(url, pem)
        onConfirmRequested: app.confirmSourceAdd(url, token, fingerprint, pem)
        onPreviewCleared: app.clearSourcePreview()
    }

    SearchKeyboardSheet {
        id: searchSheet
        open: app.searchSheetOpen
        queryText: app.searchQuery
        u: app.u
        onOpenChanged: if (open) queryText = app.searchQuery
        onCloseRequested: app.closeSearch()
        onQuerySubmitted: {
            app.searchQuery = query
            app.closeSearch()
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
            app.sendQuickAction("update_all", { include_self: app.actionableSelfUpdate })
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
        onCloseRequested: app.closeDetail()
        onInstallRequested: app.requestPlan("install", pkg.id, pkg.source_id || "")
        onUpdateRequested: app.requestPlan("update", pkg.id, pkg.source_id || "")
        onRemoveRequested: app.requestPlan("uninstall", pkg.id, pkg.source_id || "")
        onMediaRequested: app.sendQuickAction("fetch_media", { package: pkgId, urls: urls })
        onCancelQueuedRequested: app.sendQuickAction("queue_cancel", { package: pkgId, job_id: "" })
        onConfigureRequested: {
            var target = app.findInstalledById(pkg.id, pkg.source_id)
            app.closeDetail()
            app.openSettings(target)
        }
    }

    DynamicSettingsView {
        id: settingsView
        pkg: app.configuringPkg
        daemonOnline: app.daemonOnline
        busy: app.busyGlobal || !app.daemonOnline
        u: app.u
        onBackRequested: app.closeSettings()
        onSaveRequested: {
            var extra = settingsView.resetPending ? { approve_reset: settingsView.resetApproved } : null
            if (app.sendRequest("set_config", pkgId, values, revision, extra))
                settingsView.feedback = "Applying settings..."
        }
    }

    PlanApprovalSheet {
        id: planSheet
        open: app.pendingPlan !== null
        plan: app.pendingPlan
        busy: app.busyGlobal
        daemonOnline: app.daemonOnline
        u: app.u
        onApproveRequested: app.approvePlan()
        onCancelRequested: app.closePlanApproval()
        onReviewAgainRequested: app.replanPending()
    }

    ConfirmActionSheet {
        id: confirmSheet
        open: app.confirmOpen
        title: "Reset Settings"
        message: app.pendingReset ? app.pendingReset.message : ""
        details: app.resetDetailsText()
        confirmLabel: "Reset and Apply"
        busy: app.busyGlobal
        daemonOnline: app.daemonOnline
        u: app.u
        onConfirmed: app.confirmResetApply()
        onCancelled: app.rejectReset()
    }

    ReinstallSheet {
        id: reinstallSheet
        open: app.reinstallSheetOpen
        version: app.selfUpdateInfo.version || ""
        instructions: app.selfUpdateInfo.reinstall_instructions || ""
        errorText: app.selfUpdateInfo.error || ""
        u: app.u
        onCloseRequested: app.closeReinstall()
    }

    // Shared Installed model from the Launcher owner; Store keeps no app registry.
    MyApps {
        id: myApps
        anchors.fill: parent
        visible: app.myAppsOpen
        snapshot: app.stateData
        onCloseRequested: app.closeMyApps()
    }

    // Neon-owned source sync summary detail sheet.
    SourceSyncSheet {
        id: sourceSyncSheet
        anchors.fill: parent
        visible: app.sourceSyncOpen
        sources: app.displaySources
        onCloseRequested: app.closeSourceSync()
    }

    // Interactive prompt modal driven by snapshot.prompt during hooks/apps.
    PromptDialog {
        id: promptDialog
        anchors.fill: parent
        visible: app.promptDialogOpen
        promptData: app.activePromptData
        u: app.u
        onAnswered: app.answerPrompt(promptId, value)
        onDismissed: app.dismissPrompt(promptId)
    }
}
