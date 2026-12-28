// Nactopus — Native Homebrew Store & Tweak Manager for PSA NAC Wave 3/4.
// Loaded from Applications > Vehicle Apps; binds to /tmp/nactopus/state.json & /tmp/nactopus/req.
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
    property string activeTab: "store"        // "store" | "manage" | "settings"
    property string selectedCategory: "All"

    // Daemon state loaded from /tmp/nactopus/state.json
    property var stateData: ({
        online: false,
        daemon_alive: false,
        nactopus_version: "0.1.0",
        repo_url: "https://repo.nactopus.org/index.json",
        device: { wave: "Wave 4", firmware: "Unknown" },
        rescue: { available: false, last_backup: "Never", partition_ok: true },
        catalog: [],
        installed: [],
        busy_pkg: "",
        last_status: ""
    })

    property var selectedPkg: null            // Opens PackageDetailSheet when non-null
    property var configuringPkg: null         // Opens DynamicSettingsView when non-null
    property bool busyGlobal: false
    property string toastMessage: ""

    readonly property bool isOnline: !!(stateData && stateData.online)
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
        if (selectedCategory === "All") return catalogList
        var out = []
        for (var i = 0; i < catalogList.length; i++) {
            if ((catalogList[i].category || "").toLowerCase() === selectedCategory.toLowerCase())
                out.push(catalogList[i])
        }
        return out
    }

    // ==================== FILE IPC (/tmp/nactopus) ====================
    function pollState() {
        var r = new XMLHttpRequest()
        r.onreadystatechange = function() {
            if (r.readyState === XMLHttpRequest.DONE && r.responseText) {
                try {
                    var parsed = JSON.parse(r.responseText)
                    if (parsed) {
                        app.stateData = parsed
                        app.busyGlobal = !!(parsed.busy_pkg && parsed.busy_pkg !== "")
                    }
                } catch (e) {}
            }
        }
        r.open("GET", "file:///tmp/nactopus/state.json")
        r.send()
    }

    function sendRequest(action, payload) {
        var reqObj = {
            id: String(Date.now()),
            action: action,
            payload: payload || {}
        }
        app.busyGlobal = true
        var r = new XMLHttpRequest()
        r.onreadystatechange = function() {
            if (r.readyState === XMLHttpRequest.DONE) {
                // Poll shortly after issuing a request so UI reflects daemon state quickly
                quickPoll.restart()
            }
        }
        r.open("PUT", "file:///tmp/nactopus/req")
        r.send(JSON.stringify(reqObj) + "\n")
    }

    Component.onCompleted: pollState()

    // Unload cleanly after 2 minutes behind another NAC screen
    Timer { interval: 120000; running: !app.shown; onTriggered: app.closeRequested() }
    Timer { interval: 2500; repeat: true; running: app.shown; onTriggered: app.pollState() }
    Timer { id: quickPoll; interval: 450; repeat: false; onTriggered: app.pollState() }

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
            source: "assets/nactopus-logo.svg"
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

            // -------------------- 1. STORE VIEW --------------------
            Item {
                visible: app.activeTab === "store"
                anchors { fill: parent; margins: Theme.px(20, app.u) }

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
                            onClicked: app.sendRequest("sync_catalog", {})
                        }
                    }
                }

                // Category filter strip
                Row {
                    id: catStrip
                    anchors {
                        top: offlineBanner.visible ? offlineBanner.bottom : parent.top
                        topMargin: offlineBanner.visible ? Theme.px(14, app.u) : 0
                        left: parent.left
                        right: parent.right
                    }
                    height: Theme.px(46, app.u)
                    spacing: Theme.px(10, app.u)

                    Repeater {
                        model: ["All", "Camera", "UI", "Telemetry", "System"]
                        Rectangle {
                            property bool isSel: app.selectedCategory === modelData
                            height: Theme.px(44, app.u)
                            width: catPillLbl.implicitWidth + Theme.px(28, app.u)
                            radius: Theme.px(22, app.u)
                            color: isSel ? Theme.colors.accent : Theme.colors.bgSurface
                            border.width: 1
                            border.color: isSel ? Theme.colors.accent : Theme.colors.borderSubtle

                            Label {
                                id: catPillLbl
                                anchors.centerIn: parent
                                text: modelData
                                color: isSel ? Theme.colors.bgBase : Theme.colors.textSecondary
                                font.pixelSize: Theme.px(Theme.typography.caption, app.u)
                                font.weight: isSel ? Font.Bold : Font.Normal
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: app.selectedCategory = modelData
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
                            busy: app.stateData.busy_pkg === modelData.id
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
                anchors { fill: parent; margins: Theme.px(20, app.u) }

                Quick.ListView {
                    id: manageList
                    anchors.fill: parent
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
                        busy: app.stateData.busy_pkg === modelData.id
                        onClicked: app.selectedPkg = pkg
                        onToggleEnabled: app.sendRequest(enabled ? "enable" : "disable", { id: pkgId })
                        onConfigureRequested: app.configuringPkg = pkg
                        onRemoveRequested: app.sendRequest("remove", { id: pkg.id })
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

            // -------------------- 3. SETTINGS VIEW --------------------
            Quick.Flickable {
                visible: app.activeTab === "settings"
                anchors { fill: parent; margins: Theme.px(24, app.u) }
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
                                onClicked: app.sendRequest("check_updates", {})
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
                                    color: (app.stateData.rescue && app.stateData.rescue.available) ? Theme.colors.successSoft : Theme.colors.warningSoft
                                    anchors.verticalCenter: parent.verticalCenter

                                    Label {
                                        id: rStatLbl
                                        anchors.centerIn: parent
                                        text: (app.stateData.rescue && app.stateData.rescue.available) ? "PROTECTED" : "NO BACKUP"
                                        color: (app.stateData.rescue && app.stateData.rescue.available) ? Theme.colors.success : Theme.colors.warning
                                        font.pixelSize: Theme.px(Theme.typography.badge, app.u)
                                        font.weight: Font.Bold
                                    }
                                }
                            }

                            Label {
                                text: "Last Snapshot: " + ((app.stateData.rescue && app.stateData.rescue.last_backup) ? app.stateData.rescue.last_backup : "Never")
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
                                onClicked: app.sendRequest("create_backup", {})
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
                                source: "assets/nactopus-logo.svg"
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
    PackageDetailSheet {
        id: detailSheet
        pkg: app.selectedPkg
        deviceInfo: app.stateData.device || ({})
        installedIds: app.installedIdList()
        busy: app.busyGlobal
        u: app.u
        onCloseRequested: app.selectedPkg = null
        onInstallRequested: app.sendRequest("install", { id: pkg.id })
        onUpdateRequested: app.sendRequest("update", { id: pkg.id })
        onRemoveRequested: app.sendRequest("remove", { id: pkg.id })
        onConfigureRequested: {
            var target = pkg
            app.selectedPkg = null
            app.configuringPkg = target
        }
    }

    DynamicSettingsView {
        id: settingsView
        pkg: app.configuringPkg
        busy: app.busyGlobal
        u: app.u
        onBackRequested: app.configuringPkg = null
        onSaveRequested: {
            app.sendRequest("set_config", { id: pkgId, values: values })
            settingsView.dirty = false
            settingsView.feedback = "Settings sent to daemon."
        }
    }
}
