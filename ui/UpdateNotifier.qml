// Fault-isolated boot update prompt overlay loaded by Applications menu when NactopusApp is inactive.
import QtQuick 2.0
import UiKit 1.0
import "components"

Item {
    id: notifier
    anchors.fill: parent
    visible: shown && dialogOpen

    property bool shown: false
    property var stateData: null
    property bool daemonOnline: false
    property bool localDismissed: false
    property string dismissedPromptKey: ""
    property double lastHeartbeat: -1
    property double lastHeartbeatAt: 0
    property int reqSeq: 0
    property real u: height > 0 ? height / 631 : 1

    readonly property bool dialogOpen: shouldShowPrompt(stateData)

    signal openStoreRequested()

    onShownChanged: {
        if (shown) pollState()
    }

    function promptKey(prompt) {
        if (!prompt) return ""
        var parts = []
        if (actionableSelfUpdate(prompt)) {
            parts.push("self:" + String(prompt.self_update.version || ""))
        }
        var pkgs = prompt.package_updates || []
        for (var i = 0; i < pkgs.length; i++) {
            var p = pkgs[i]
            if (p) parts.push(String(p.id || "") + "@" + String(p.to || ""))
        }
        return parts.join("|")
    }

    function actionableSelfUpdate(prompt) {
        return !!(prompt && prompt.self_update && prompt.self_update.available === true &&
                  prompt.self_update.requires_reinstall !== true)
    }

    function shouldShowPrompt(data) {
        if (!data || !data.update_prompt) return false
        var p = data.update_prompt
        if (!p.pending || p.dismissed) return false
        var key = promptKey(p)
        if (key === "") return false
        if (notifier.localDismissed && key === notifier.dismissedPromptKey) return false
        return true
    }

    function acceptState(parsed) {
        try {
            if (!parsed || typeof parsed !== "object") return
            var now = Date.now()
            if (typeof parsed.heartbeat_ts === "number" && parsed.heartbeat_ts > 0 &&
                    parsed.heartbeat_ts !== notifier.lastHeartbeat) {
                notifier.lastHeartbeat = parsed.heartbeat_ts
                notifier.lastHeartbeatAt = now
            }
            notifier.daemonOnline = !!(parsed.daemon_alive && (notifier.lastHeartbeat <= 0 ||
                                       (now >= notifier.lastHeartbeatAt && now - notifier.lastHeartbeatAt < 25000)))
            var p = parsed.update_prompt
            if (!p || !p.pending) {
                notifier.localDismissed = false
                notifier.dismissedPromptKey = ""
            } else if (!p.dismissed && promptKey(p) !== notifier.dismissedPromptKey) {
                notifier.localDismissed = false
            }
            notifier.stateData = parsed
        } catch (e) {}
    }

    function pollState() {
        // Timer callbacks and stale loader events must not poll while the screen is hidden.
        if (!notifier.shown) return
        try {
            var r = new XMLHttpRequest()
            r.onreadystatechange = function() {
                try {
                    if (r.readyState !== XMLHttpRequest.DONE) return
                    if (r.status >= 400 || !r.responseText) return
                    var parsed = JSON.parse(r.responseText)
                    notifier.acceptState(parsed)
                } catch (err) {}
            }
            r.open("GET", "file:///tmp/nactopus/state.json")
            r.send()
        } catch (e) {}
    }

    function sendAction(action, payload) {
        try {
            notifier.reqSeq = (notifier.reqSeq || 0) + 1
            var req = {
                id: "r-" + String(Date.now()) + "-" + String(notifier.reqSeq),
                action: action
            }
            if (payload) {
                for (var k in payload) {
                    if (payload.hasOwnProperty(k)) req[k] = payload[k]
                }
            }
            var r = new XMLHttpRequest()
            r.open("PUT", "file:///tmp/nactopus/req")
            r.send(JSON.stringify(req) + "\n")
            return true
        } catch (e) {
            return false
        }
    }

    function handleUpdateNow() {
        try {
            var p = (notifier.stateData && notifier.stateData.update_prompt) ? notifier.stateData.update_prompt : null
            notifier.dismissedPromptKey = promptKey(p)
            notifier.localDismissed = true
            sendAction("update_all", { include_self: notifier.actionableSelfUpdate(p) })
            notifier.openStoreRequested()
        } catch (e) {}
    }

    function handleSkip() {
        try {
            var p = (notifier.stateData && notifier.stateData.update_prompt) ? notifier.stateData.update_prompt : null
            notifier.dismissedPromptKey = promptKey(p)
            notifier.localDismissed = true
            sendAction("dismiss_update_prompt", {})
        } catch (e) {}
    }

    Component.onCompleted: {
        if (shown) pollState()
    }

    Timer {
        interval: 10000
        repeat: true
        running: notifier.shown
        onTriggered: notifier.pollState()
    }

    UpdatePromptDialog {
        open: notifier.dialogOpen
        updatePrompt: notifier.stateData ? notifier.stateData.update_prompt : null
        busy: !!(notifier.stateData && (notifier.stateData.busy || notifier.stateData.active_job))
        daemonOnline: notifier.daemonOnline
        u: notifier.u
        onUpdateNowRequested: notifier.handleUpdateNow()
        onSkipRequested: notifier.handleSkip()
    }
}
