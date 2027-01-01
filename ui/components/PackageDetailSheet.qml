import QtQuick 2.0
import QtQuick 2.0 as Quick
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: sheet
    anchors.fill: parent
    visible: pkg !== null

    property var pkg: null
    property var deviceInfo: ({})     // { wave: "Wave 4", firmware: "44.07.05.22_NAC-r0", hardware: [] }
    property var installedIds: []     // Array of installed package IDs for conflict detection
    property var installedList: []
    property var mediaCache: ({})
    property var activeJob: null
    property var queueList: []
    property bool daemonOnline: true
    property bool isOnline: true
    property string loadedPkgId: ""
    property string requestedMediaPkgId: ""
    property int lightboxIndex: -1

    onIsOnlineChanged: {
        if (isOnline && pkg && requestedMediaPkgId === pkg.id) {
            requestMissingMedia()
        }
    }

    onPkgChanged: {
        var nextId = pkg ? pkg.id : ""
        if (nextId !== loadedPkgId) {
            loadedPkgId = nextId
            statusMessage = ""
            lightboxIndex = -1
            bodyScroll.contentY = 0
            requestedMediaPkgId = ""
        }
    }

    readonly property bool isQuarantined: !!(pkg && pkg.quarantined === true)
    readonly property bool verified: !!(pkg && pkg.verified === true && pkg.browse_only !== true && pkg.unsigned !== true &&
        pkg.trusted_unsigned !== true && pkg.key_changed !== true && pkg.signature_verified !== false &&
        pkg.error_code !== "bad_signature" && pkg.error_code !== "key_changed")
    readonly property bool installAllowed: !pkg ? false :
        (typeof pkg.install_allowed === "boolean" ? pkg.install_allowed :
         (pkg.key_changed === true ? false :
          (pkg.trusted_unsigned === true ? true :
           (pkg.browse_only === true || pkg.unsigned === true ? false : pkg.verified === true))))
    readonly property bool signatureFailure: !!(pkg && (pkg.key_changed === true || pkg.error_code === "bad_signature" ||
        pkg.error_code === "key_changed" || String(pkg.signature_status || "").toLowerCase() === "invalid"))
    readonly property bool isStale: !!(pkg && pkg.stale === true)
    readonly property bool isIncompatible: {
        if (!pkg) return false
        if (pkg.compatible === false || (pkg.compatibility && pkg.compatibility.compatible === false)) return true
        if (pkg.firmware && pkg.firmware.length > 0 && deviceInfo && deviceInfo.firmware && deviceInfo.firmware !== "Unknown") {
            if (pkg.firmware.indexOf(deviceInfo.firmware) < 0) return true
        }
        if (!pkg.hardware || !pkg.hardware.length) return false
        var devHw = (deviceInfo && deviceInfo.hardware) ? deviceInfo.hardware : []
        if (devHw.length === 0) return false
        for (var i = 0; i < pkg.hardware.length; i++)
            if (devHw.indexOf(pkg.hardware[i]) >= 0) return false
        return true
    }

    property bool busy: false
    property string statusMessage: ""
    property real u: height > 0 ? height / 631 : 1

    signal closeRequested()
    signal installRequested(var pkg)
    signal updateRequested(var pkg)
    signal removeRequested(var pkg)
    signal configureRequested(var pkg)
    signal mediaRequested(string pkgId, var urls)
    signal cancelQueuedRequested(string pkgId)

    readonly property bool isInstalled: !!(pkg && pkg.installed)
    readonly property bool isExample: !!(pkg && pkg.example === true)
    readonly property bool hasUpdate: !!(pkg && pkg.update_available)
    readonly property bool hasSettings: {
        for (var i = 0; pkg && i < installedList.length; i++) {
            var installed = installedList[i]
            if (installed.id === pkg.id && installed.source_id === pkg.source_id) return !!(installed.settings_schema && installed.settings_schema.length)
        }
        return false
    }
    readonly property string changelogText: pkg ? Theme.formatChangelog(pkg.changelog) : ""
    readonly property var screenshots: screenshotList()
    readonly property var currentJob: packageJob()

    function screenshotList() {
        var out = []
        if (!pkg || !pkg.screenshots || !pkg.screenshots.length) return out
        var limit = Math.min(4, pkg.screenshots.length)
        for (var i = 0; i < limit; i++) {
            var url = pkg.screenshots[i]
            if (url && String(url).indexOf("https://") === 0) out.push(String(url))
        }
        return out
    }

    function missingMediaUrls() {
        var out = []
        if (!pkg) return out
        var shots = screenshotList()
        for (var i = 0; i < shots.length; i++) {
            if (!Theme.cachedMedia(mediaCache, shots[i])) out.push(shots[i])
        }
        return out
    }

    function requestMissingMedia() {
        if (!pkg || !daemonOnline || !isOnline) return
        var missing = missingMediaUrls()
        if (missing.length > 0) {
            requestedMediaPkgId = pkg.id
            mediaRequested(pkg.id, missing)
        }
    }

    function packageJob() {
        if (!pkg) return { state: "", percent: 0, phase: "", detail: "" }
        if (activeJob && activeJob.package === pkg.id) {
            return {
                state: "active",
                percent: Math.max(0, Math.min(100, Math.round(activeJob.percent || 0))),
                phase: activeJob.phase || "",
                detail: activeJob.detail || ""
            }
        }
        var q = queueList || []
        for (var i = 0; i < q.length; i++) {
            if (q[i] && q[i].package === pkg.id) {
                return { state: "queued", percent: 0, phase: "queued", detail: "" }
            }
        }
        return { state: "", percent: 0, phase: "", detail: "" }
    }

    function activeConflicts() {
        if (!pkg) return []
        var out = []
        for (var i = 0; pkg.conflicts && i < pkg.conflicts.length; i++) {
            var cid = pkg.conflicts[i]
            if (installedIds && installedIds.indexOf(cid) !== -1) out.push(cid)
        }
        for (var j = 0; j < installedList.length; j++) {
            var other = installedList[j]
            if (other.conflicts && other.conflicts.indexOf(pkg.id) >= 0 && out.indexOf(other.id) < 0)
                out.push(other.id)
        }
        return out
    }

    readonly property var conflicts: activeConflicts()
    readonly property bool thirdParty: !!pkg && pkg.official === false
    readonly property string trustLabel: {
        if (!pkg) return ""
        if (thirdParty) {
            if (verified) return "VERIFIED 3RD-PARTY"
            if (installAllowed) return "UNSIGNED 3RD-PARTY"
            return "3RD-PARTY · BROWSE-ONLY"
        }
        if (verified) return "VERIFIED OFFICIAL"
        if (installAllowed) return "OFFICIAL"
        return "OFFICIAL · BROWSE-ONLY"
    }
    readonly property string warnings: {
        if (!pkg) return ""
        var notes = []
        if (thirdParty) notes.push("Third-party source: " + (pkg.source_name || pkg.source_id || "Unknown") + " — only install packages from maintainers you trust.")
        if (signatureFailure) notes.push("Signature failure: publisher key changed or signature is invalid — do not install or update until re-enrolled.")
        else if (!verified && installAllowed) notes.push("Unsigned source: packages can run code with system privileges on your head unit.")
        else if (!verified) notes.push("Browse-only: source signature is not verified.")
        if (verified && !installAllowed) notes.push("Browse-only: source policy disables installs and updates for this source.")
        if (isStale) notes.push("Source cache is stale — refresh before installing or updating.")
        if (isQuarantined) notes.push("Quarantined: " + (pkg.quarantine_reason || "Installation blocked"))
        if (isIncompatible) notes.push(pkg.compat_reason || "Incompatible firmware or hardware")
        if (conflicts.length) notes.push("Conflicts with " + conflicts.join(", "))
        if (isExample) notes.push("Example package")
        return notes.join("\n")
    }

    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", "#000000") }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }            // touches do not reach the page below

    Item {
        id: header
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: Theme.ambiance(Style, "fcb_header_height", Theme.px(88, u))

        BackButton {
            id: arrow
            width: ScreenInfo.dpiPx(80)
            height: parent.height
            onClicked: sheet.closeRequested()
            VerticalSeparator { anchors.right: parent.right; visible: !arrow.pressed }
        }
        Label {
            anchors { left: arrow.right; leftMargin: Theme.ambiance(Style, "global_margin_4", 24); right: noteLabel.left; verticalCenter: parent.verticalCenter }
            color: Theme.ambiance(Style, "global_header_font_color", "#FFFFFF")
            font.capitalization: Theme.ambiance(Style, "global_header_font_capitalize", Font.MixedCase)
            font.family: Theme.ambiance(Style, "global_header_font_family", "Peugeot")
            font.pixelSize: Theme.ambiance(Style, "global_header_font_size", 34 * u)
            font.weight: Font.Light
            textFormat: Text.PlainText
            elide: Text.ElideRight
            maximumLineCount: 1
            text: sheet.pkg ? (sheet.pkg.name || sheet.pkg.id) : ""
        }
        NacText {
            id: noteLabel
            anchors { right: parent.right; rightMargin: 24 * u; verticalCenter: parent.verticalCenter }
            width: parent.width * 0.42
            horizontalAlignment: Text.AlignRight
            color: sheet.thirdParty || !sheet.verified ? Theme.ambiance(Style, "color_orange", "#F59E0B") : Theme.ambiance(Style, "color_info", "#A8B5C2")
            text: sheet.pkg ? (sheet.pkg.version || "") + "  ·  " + sheet.trustLabel : ""
        }
        Rectangle {
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: Theme.ambiance(Style, "global_header_bottom_line_height", 2)
            color: Theme.ambiance(Style, "global_header_bottom_line_color", "#2EA8E6")
        }
    }
    Quick.Flickable {
        id: bodyScroll
        anchors { top: header.bottom; topMargin: 14 * u; bottom: progress.top; left: parent.left; right: parent.right; leftMargin: 32 * u; rightMargin: 120 * u }
        contentHeight: body.height + 24 * u
        boundsBehavior: Quick.Flickable.StopAtBounds
        clip: true
        Column {
            id: body
            width: bodyScroll.width
            spacing: 16 * u
            NacText {
                width: parent.width; size: 28 * u
                visible: text !== ""
                maximumLineCount: 100; wrapMode: Text.Wrap
                color: Theme.ambiance(Style, "color_orange", "#F59E0B")
                text: sheet.warnings
            }
            NacText {
                width: parent.width; size: 32 * u
                textFormat: Text.PlainText
                maximumLineCount: 1000; wrapMode: Text.Wrap
                text: sheet.pkg ? (sheet.pkg.description || sheet.pkg.summary || "") : ""
            }
            NacText { visible: !!sheet.changelogText; size: 34 * u; text: "What's New" }
            NacText {
                width: parent.width; size: 28 * u
                color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                visible: !!text; maximumLineCount: 1000; wrapMode: Text.Wrap
                text: sheet.changelogText
            }
            LabelButton {
                visible: sheet.screenshots.length > 0
                width: Math.max(240 * u, label.implicitWidth + 48 * u); height: 72 * u
                text: sheet.requestedMediaPkgId ? "Reload Screenshots" : "Screenshots"
                enabled: sheet.isOnline && sheet.daemonOnline
                onClicked: sheet.requestMissingMedia()
            }
            Row {
                visible: sheet.requestedMediaPkgId !== "" || !sheet.missingMediaUrls().length
                spacing: 12 * u
                Repeater {
                    model: sheet.screenshots
                    Item {
                        width: Math.max(0, body.width / 4 - 12 * u); height: width * 0.56
                        Image {
                            id: shotImage
                            anchors.fill: parent
                            source: Theme.cachedMedia(sheet.mediaCache, modelData)
                            asynchronous: true; cache: false
                            fillMode: Image.PreserveAspectFit
                            MouseArea { anchors.fill: parent; enabled: shotImage.status === Image.Ready; onClicked: sheet.lightboxIndex = index }
                        }
                        NacText {
                            anchors.centerIn: parent
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            visible: shotImage.status === Image.Error
                            size: 22 * u
                            color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                            text: "Image unavailable"
                        }
                    }
                }
            }
        }
    }
    NacScroller {
        list: bodyScroll
        line: 96 * u
        anchors { top: bodyScroll.top; bottom: bodyScroll.bottom; right: parent.right }
        width: 110 * u
    }
    NacText {
        id: progress
        anchors.bottom: actions.top
        width: parent.width; height: text ? 52 * u : 0
        text: sheet.currentJob.state === "active" ? sheet.currentJob.phase + "  " + sheet.currentJob.percent + "%  " + sheet.currentJob.detail :
              sheet.currentJob.state === "queued" ? "QUEUED" : sheet.statusMessage
        Rectangle {
            visible: sheet.currentJob.state === "active"
            anchors.bottom: parent.bottom
            width: parent.width * sheet.currentJob.percent / 100; height: 6 * u
            color: Theme.ambiance(Style, "color_1", "#2EA8E6")
        }
    }
    Rectangle { width: parent.width; height: 2; anchors.bottom: actions.top; color: Theme.ambiance(Style, "color_1", "#2EA8E6") }
    Row {
        id: actions
        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter }
        height: 84 * u
        spacing: 24 * u
        LabelButton {
            width: 220 * u; height: parent.height
            visible: !sheet.currentJob.state && (!sheet.isInstalled || sheet.hasUpdate)
            enabled: sheet.daemonOnline && !sheet.busy && sheet.installAllowed && !sheet.signatureFailure && !sheet.isExample && !sheet.isIncompatible && !sheet.isQuarantined && !sheet.isStale && !sheet.conflicts.length
            text: sheet.hasUpdate ? "Update" : "Install"
            onClicked: if (sheet.hasUpdate) sheet.updateRequested(sheet.pkg); else sheet.installRequested(sheet.pkg)
        }
        LabelButton {
            visible: sheet.currentJob.state === "queued"
            width: 200 * u; height: parent.height; text: "Cancel"
            enabled: sheet.daemonOnline
            onClicked: sheet.cancelQueuedRequested(sheet.pkg.id)
        }
        LabelButton {
            visible: sheet.hasSettings && sheet.isInstalled
            width: 240 * u; height: parent.height; text: "Configure"
            enabled: sheet.daemonOnline && !sheet.busy
            onClicked: sheet.configureRequested(sheet.pkg)
        }
        LabelButton {
            visible: sheet.isInstalled && !sheet.currentJob.state
            width: 200 * u; height: parent.height; text: "Remove"
            enabled: sheet.daemonOnline && !sheet.busy
            onClicked: sheet.removeRequested(sheet.pkg)
        }
        LabelButton { width: 180 * u; height: parent.height; text: "Close"; onClicked: sheet.closeRequested() }
    }
    Item {
        id: lightbox
        anchors.fill: parent
        visible: sheet.lightboxIndex >= 0
        Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", "#000000") }
        MouseArea { anchors.fill: parent }
        Image {
            id: lightboxImage
            anchors { fill: parent; bottomMargin: 88 * u }
            source: lightbox.visible && sheet.lightboxIndex >= 0 && sheet.lightboxIndex < sheet.screenshots.length ? Theme.cachedMedia(sheet.mediaCache, sheet.screenshots[sheet.lightboxIndex]) : ""
            asynchronous: true; cache: false
            fillMode: Image.PreserveAspectFit
        }
        NacText {
            anchors.centerIn: lightboxImage
            size: 28 * u
            visible: lightbox.visible && lightboxImage.status === Image.Error
            text: "Image unavailable"
        }
        Row {
            anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter }
            LabelButton { width: 220 * u; height: 88 * u; text: "Prev"; enabled: sheet.lightboxIndex > 0; onClicked: sheet.lightboxIndex-- }
            LabelButton { width: 220 * u; height: 88 * u; text: "Close"; onClicked: sheet.lightboxIndex = -1 }
            LabelButton { width: 220 * u; height: 88 * u; text: "Next"; enabled: sheet.lightboxIndex + 1 < sheet.screenshots.length; onClicked: sheet.lightboxIndex++ }
        }
    }
}
