// Nactopus — host for one installed app's local QML entrypoint.
// App contract: the root item may declare property var settings (assigned a
// frozen deep copy on load; changes are local and never persisted) and
// signal closeRequested() to return to My Apps. Arbitrary QML is trusted code.
// The daemon validates the installed tree and publishes an immutable,
// content-addressed RAM mirror. Loading that generation (never the installed
// URL directly) also cache-busts every package-relative QML/JS import.
import QtQuick 2.0
import UiKit 1.0
import "NactopusTheme.js" as Theme
import "components"

Item {
    id: host
    anchors.fill: parent
    visible: active
    focus: active

    property bool active: false
    property string installedRoot: "/opt/nactopus/packages"
    property string runtimeRoot: "/tmp/nactopus"
    property string packageId: ""
    property string packageName: ""
    property string entrypoint: ""
    property var settings: ({})
    property string state: "idle"        // "idle" | "preparing" | "loading" | "ready" | "error"
    property string errorMessage: ""
    property bool failed: false
    property string launchToken: ""
    property string launchGeneration: ""
    property string pendingGeneration: ""
    property string pendingLaunchToken: ""
    property int launchSequence: 0
    property int launchPollSequence: 0
    property bool launchPollInFlight: false
    property int launchTimeoutMs: 60000
    property real u: height > 0 ? height / 631 : 1

    // The installed URL is only a validation/lifecycle binding. Loader.source
    // uses the daemon-approved content generation below, never this URL.
    readonly property string entrypointUrl: resolveEntrypoint(installedRoot, packageId, entrypoint)
    readonly property string loaderUrl: loaderUrlFor(runtimeRoot, packageId, entrypoint, launchGeneration)
    readonly property string launchRequestUrl: launchRequestUrlFor(runtimeRoot)

    signal closeRequested()
    signal loadFailed(string message)

    // Let the active app's ID, root and entrypoint bindings settle together.
    Timer {
        id: loadTimer
        interval: 1
        repeat: false
        onTriggered: host.prepareLoad()
    }
    // Qt 5.5 can stall Loader incubation when source changes inside an XHR
    // callback. Defer only that assignment; Qt.callLater is unavailable here.
    Timer {
        id: deferTimer
        interval: 1
        repeat: false
        onTriggered: host.commitPendingGeneration()
    }
    Timer {
        interval: 200
        repeat: true
        running: host.active && host.state === "preparing"
        onTriggered: host.pollLaunchResult()
    }
    Timer {
        interval: host.launchTimeoutMs
        repeat: false
        running: host.active && host.state === "preparing"
        onTriggered: host.failLoad("Timed out while preparing the app. Close other apps or try again.")
    }
    Timer {
        interval: 30000
        repeat: true
        running: host.active && host.launchToken !== "" && !host.failed
        onTriggered: host.sendLaunchAction("heartbeat_launch", host.launchToken)
    }
    onActiveChanged: {
        loadTimer.stop()
        resetLoadState()
        if (active) loadTimer.restart()
    }
    onEntrypointUrlChanged: if (active) {
        loadTimer.stop()
        resetLoadState()
        loadTimer.restart()
    }
    Component.onCompleted: if (active) loadTimer.restart()

    // ==================== Validation & settings ====================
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

    function launchTokenValid(token) {
        return typeof token === "string" && token.length > 0 && token.length <= 80 &&
               /^[A-Za-z0-9-]+$/.test(token)
    }

    function generationValid(generation) {
        return typeof generation === "string" && /^[0-9a-f]{64}$/.test(generation)
    }

    // A generation covers every actual package file + manifest + entrypoint.
    // Relative imports inherit this directory, so changes cannot reuse the old
    // QQmlEngine cache entry. Identical content intentionally keeps the same URL.
    function loaderUrlFor(root, id, path, generation) {
        if (!rootValid(root) || !idValid(id) || !entrypointValid(path) || !generationValid(generation)) return ""
        return "file://" + root + "/launch/" + id + "-" + generation + "/package/" + id + "/" + path
    }

    function launchRequestUrlFor(root) {
        if (!rootValid(root)) return ""
        return "file://" + root + "/launch-req"
    }

    function launchResultUrlFor(root, token, poll) {
        if (!rootValid(root) || !launchTokenValid(token) || !/^[0-9]+$/.test(String(poll))) return ""
        return "file://" + root + "/launch-results/" + token + ".json?nactopus_poll=" + String(poll)
    }

    function newLoadToken() {
        launchSequence += 1
        // This token names only the lease/result file, not the QML cache key.
        return String(Date.now()) + "-" + String(launchSequence) + "-" + String(Math.random()).replace(".", "")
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

    function settingsCopy() {
        var source = settings && typeof settings === "object" && !Array.isArray(settings) ? settings : {}
        return freezeValue(cloneValue(source, 0), 0)
    }

    function attachSettings(item) {
        if (!item) return
        var copy = settingsCopy()
        try { item.settings = copy } catch (e) {}
    }

    function sendLaunchAction(action, token) {
        if (!launchTokenValid(token) || launchRequestUrlFor(runtimeRoot) === "") return false
        var prefix = action === "prepare_launch" ? "prepare-" :
                     (action === "heartbeat_launch" ? "heartbeat-" : "release-")
        var rid = action === "prepare_launch" ? prefix + token :
                  prefix + token + "-" + String(Date.now()) + "-" + String(launchSequence)
        var request = { id: rid, action: action, token: token }
        if (action === "prepare_launch") request.package = packageId
        var r = new XMLHttpRequest()
        if (action === "prepare_launch") {
            r.onreadystatechange = function() {
                if (r.readyState !== XMLHttpRequest.DONE || token !== launchToken || failed) return
                // Local file URLs can report status zero. The result file confirms delivery.
                if (r.status && (r.status < 200 || r.status >= 300))
                    failLoad("Could not write the app launch request.")
            }
        }
        try {
            r.open("PUT", launchRequestUrlFor(runtimeRoot))
            r.send(JSON.stringify(request) + "\n")
            return true
        } catch (e) {
            if (action === "prepare_launch") failLoad("Could not write the app launch request.")
            return false
        }
    }

    function releaseLaunch(token) {
        if (!launchTokenValid(token)) return false
        return sendLaunchAction("release_launch", token)
    }

    function cancelPendingGeneration() {
        deferTimer.stop()
        pendingGeneration = ""
        pendingLaunchToken = ""
    }

    function commitPendingGeneration() {
        var token = pendingLaunchToken
        var generation = pendingGeneration
        pendingGeneration = ""
        pendingLaunchToken = ""
        // Timer.stop() cannot recall an already queued callback. Recheck the
        // lease and lifecycle so a stale callback can never load an old app.
        if (!active || failed || state !== "loading" || token === "" || token !== launchToken) return false
        if (!generationValid(generation) || loaderUrlFor(runtimeRoot, packageId, entrypoint, generation) === "") {
            failLoad("The app launch response contained an unsafe URL.")
            return false
        }
        launchGeneration = generation
        return true
    }

    function resetLoadState() {
        // Clearing the generation unloads Loader before another launch. The
        // lease token is released independently, including while preparing.
        cancelPendingGeneration()
        releaseLaunch(launchToken)
        launchPollSequence += 1
        launchPollInFlight = false
        launchToken = ""
        launchGeneration = ""
        state = "idle"
        failed = false
        errorMessage = ""
    }

    function prepareLoad() {
        if (!active) return
        cancelPendingGeneration()
        releaseLaunch(launchToken)
        launchPollSequence += 1
        launchPollInFlight = false
        launchToken = ""
        launchGeneration = ""
        failed = false
        errorMessage = ""
        if (entrypointUrl === "" || launchRequestUrlFor(runtimeRoot) === "") {
            failLoad("App entrypoint is invalid or missing.")
        } else {
            launchToken = newLoadToken()
            state = "preparing"
            sendLaunchAction("prepare_launch", launchToken)
        }
    }

    function acceptLaunchResult(parsed, token) {
        if (token !== launchToken || state !== "preparing") return false
        if (!parsed || typeof parsed !== "object" || Array.isArray(parsed) || parsed.id !== token) return false
        launchPollInFlight = false
        if (parsed.ok !== true) {
            failLoad(String(parsed.message || "The app could not be prepared."))
            return true
        }
        var data = parsed.data
        if (!data || typeof data !== "object" || Array.isArray(data) ||
            data.token !== token || data.package !== packageId || data.entrypoint !== entrypoint ||
            !generationValid(data.generation) || !generationValid(data.payload_sha256) ||
            !generationValid(data.manifest_sha256)) {
            failLoad("The app launch response was invalid.")
            return true
        }
        var expected = loaderUrlFor(runtimeRoot, packageId, entrypoint, data.generation)
        if (expected === "" || data.url !== expected) {
            failLoad("The app launch response contained an unsafe URL.")
            return true
        }
        cancelPendingGeneration()
        state = "loading"
        pendingGeneration = data.generation
        pendingLaunchToken = token
        deferTimer.restart()
        return true
    }

    function pollLaunchResult() {
        if (!active || state !== "preparing" || launchPollInFlight) return
        var token = launchToken
        var sequence = launchPollSequence + 1
        launchPollSequence = sequence
        var url = launchResultUrlFor(runtimeRoot, token, sequence)
        if (url === "") {
            failLoad("The app launch response path was invalid.")
            return
        }
        var r = new XMLHttpRequest()
        launchPollInFlight = true
        r.onreadystatechange = function() {
            if (r.readyState !== XMLHttpRequest.DONE || token !== launchToken || sequence !== launchPollSequence) return
            launchPollInFlight = false
            if (state !== "preparing" || (r.status && r.status >= 400)) return
            try {
                if (r.responseText) acceptLaunchResult(JSON.parse(r.responseText), token)
            } catch (e) {}
        }
        try {
            r.open("GET", url)
            r.send()
        } catch (e) {
            if (token === launchToken) launchPollInFlight = false
        }
    }

    function failLoad(message) {
        if (failed) return
        cancelPendingGeneration()
        failed = true
        state = "error"
        errorMessage = String(message || "The app failed to load.")
        releaseLaunch(launchToken)
        launchGeneration = ""
        launchPollInFlight = false
        loadFailed(errorMessage)
    }

    // ==================== UI ====================
    Loader {
        id: appLoader
        anchors.fill: parent
        active: host.active && !host.failed && host.loaderUrl !== ""
        source: host.loaderUrl

        onLoaded: if (item && host.active && !host.failed && host.state === "loading" && host.launchGeneration !== "") {
            host.state = "ready"
            host.attachSettings(item)
            try { if (item.forceActiveFocus) item.forceActiveFocus() } catch (e) {}
        }
        onStatusChanged: {
            if (status === Loader.Error && host.active && !host.failed &&
                host.state === "loading" && host.launchGeneration !== "")
                host.failLoad("The app failed to load. It may be damaged or incompatible.")
        }
    }
    Connections {
        target: appLoader.item
        ignoreUnknownSignals: true
        onCloseRequested: host.closeRequested()
    }

    Rectangle {
        anchors.fill: parent
        visible: host.state === "preparing" || host.state === "loading" || host.state === "error"
        color: Theme.ambiance(Style, "global_content_background_color", "#000000")
        Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
        MouseArea { anchors.fill: parent }

        NacText {
            anchors.centerIn: parent
            visible: host.state === "preparing" || host.state === "loading"
            size: 32 * host.u
            color: Theme.ambiance(Style, "color_info", "#A8B5C2")
            text: "Opening " + (host.packageName || host.packageId || "app") + "..."
        }
        Column {
            visible: host.state === "error"
            anchors.centerIn: parent
            width: parent.width - 120 * host.u
            spacing: 20 * host.u
            NacText {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                size: 44 * host.u
                color: Theme.ambiance(Style, "color_orange", "#F59E0B")
                text: "App could not open"
            }
            NacText {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                size: 28 * host.u
                maximumLineCount: 6
                wrapMode: Text.WordWrap
                color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                text: host.errorMessage
            }
            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                height: 84 * host.u
                LabelButton {
                    width: 260 * host.u
                    height: parent.height
                    text: "Back"
                    onClicked: host.closeRequested()
                }
            }
        }
    }
}
