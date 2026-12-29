// Modal detail & action sheet for inspecting, installing, updating, or removing a package.
import QtQuick 2.0
import QtQuick 2.0 as Quick
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: sheet
    anchors.fill: parent
    visible: pkg !== null

    property var pkg: null
    property var deviceInfo: ({})     // { wave: "Wave 4", firmware: "44.07.05.22_NAC-r0", ... }
    property var installedIds: []     // Array of installed package IDs for conflict detection
    property var installedList: []
    property bool daemonOnline: true
    property string loadedPkgId: ""
    onPkgChanged: {
        var nextId = pkg ? pkg.id : ""
        if (nextId !== loadedPkgId) {
            loadedPkgId = nextId
            statusMessage = ""
            bodyScroll.contentY = 0
        }
    }
    readonly property bool isQuarantined: !!(pkg && pkg.quarantined === true)
    readonly property bool isIncompatible: {
        if (!pkg) return false
        if (pkg.compatible === false || (pkg.compatibility && pkg.compatibility.compatible === false)) return true
        if (pkg.firmware && pkg.firmware.indexOf(deviceInfo.firmware) < 0) return true
        if (!pkg.hardware || !pkg.hardware.length) return false
        for (var i = 0; i < pkg.hardware.length; i++)
            if ((deviceInfo.hardware || []).indexOf(pkg.hardware[i]) >= 0) return false
        return true
    }
    property bool busy: false
    property string statusMessage: ""
    property real u: height / 631

    signal closeRequested()
    signal installRequested(var pkg)
    signal updateRequested(var pkg)
    signal removeRequested(var pkg)
    signal configureRequested(var pkg)

    readonly property bool isInstalled: !!(pkg && pkg.installed)
    readonly property bool isExample: !!(pkg && pkg.example === true)
    readonly property bool hasUpdate: !!(pkg && pkg.update_available)
    readonly property bool hasSettings: {
        for (var i = 0; pkg && i < installedList.length; i++) {
            var installed = installedList[i]
            if (installed.id === pkg.id) return !!(installed.settings_schema && installed.settings_schema.length)
        }
        return false
    }

    function resolveIcon(iconPath) {
        if (!iconPath) return "../assets/nactopus-logo.png"
        var s = String(iconPath)
        if (s.indexOf("file://") === 0 || s.indexOf("http://") === 0 || s.indexOf("https://") === 0 || s.indexOf("../") === 0)
            return s
        return "../assets/nactopus-logo.png"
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

    function compatList() {
        if (!pkg) return []
        var badges = []
        if (isQuarantined) badges.push({ label: "QUARANTINED", ok: false })
        var i
        if (pkg.firmware && pkg.firmware.length) {
            for (i = 0; i < pkg.firmware.length; i++)
                badges.push({ label: "FW " + pkg.firmware[i], ok: true })
        }
        if (pkg.hardware && pkg.hardware.length) {
            for (i = 0; i < pkg.hardware.length; i++)
                badges.push({ label: pkg.hardware[i], ok: true })
        }
        if (pkg.compatibility) {
            if (pkg.compatibility.hardware && pkg.compatibility.hardware.length) {
                for (i = 0; i < pkg.compatibility.hardware.length; i++)
                    badges.push({ label: pkg.compatibility.hardware[i], ok: true })
            }
            if (pkg.compatibility.min_firmware) {
                badges.push({ label: "FW >= " + pkg.compatibility.min_firmware, ok: true })
            }
            if (pkg.compatibility.compatible === false) {
                badges.push({ label: "INCOMPATIBLE HW/FW", ok: false })
            }
        }
        if (badges.length === 0) {
            badges.push({ label: "NAC Wave 3 / 4", ok: true })
        }
        return badges
    }

    // Dimmed scrim blocking touches underneath
    Rectangle {
        anchors.fill: parent
        color: Theme.colors.bgModalScrim
    }
    MouseArea {
        anchors.fill: parent
        onClicked: if (!sheet.busy) sheet.closeRequested()
    }

    // Modal card
    Rectangle {
        id: panel
        anchors.centerIn: parent
        width: Math.min(parent.width - Theme.px(80, sheet.u), Theme.px(920, sheet.u))
        height: Math.min(parent.height - Theme.px(56, sheet.u), Theme.px(540, sheet.u))
        radius: Theme.px(14, sheet.u)
        color: Theme.colors.bgSidebar
        border.width: Math.max(1, Math.round(2 * sheet.u))
        border.color: Theme.colors.borderStrong

        // Absorb clicks inside modal
        MouseArea { anchors.fill: parent }

        // Header
        Item {
            id: modalHeader
            anchors { top: parent.top; left: parent.left; right: parent.right; margins: Theme.px(24, sheet.u) }
            height: Theme.px(74, sheet.u)

            Rectangle {
                id: iconBox
                width: Theme.px(68, sheet.u)
                height: Theme.px(68, sheet.u)
                radius: Theme.px(12, sheet.u)
                color: Theme.colors.bgSurfaceElevated
                border.width: 1
                border.color: Theme.colors.borderSubtle
                anchors.verticalCenter: parent.verticalCenter

                Image {
                    anchors { fill: parent; margins: Theme.px(8, sheet.u) }
                    source: sheet.resolveIcon(sheet.pkg ? sheet.pkg.icon : "")
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                }
            }

            Column {
                anchors { left: iconBox.right; leftMargin: Theme.px(16, sheet.u); right: closeBtn.left; rightMargin: Theme.px(12, sheet.u); verticalCenter: parent.verticalCenter }
                spacing: Theme.px(4, sheet.u)

                Label {
                    width: parent.width
                    text: sheet.pkg ? (sheet.pkg.name || sheet.pkg.id) : ""
                    color: Theme.colors.textPrimary
                    font.pixelSize: Theme.px(Theme.typography.h2, sheet.u)
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }

                Label {
                    width: parent.width
                    text: sheet.pkg
                          ? ("v" + (sheet.pkg.version || "0.0.0")
                             + (sheet.pkg.author ? "  \u00b7  by " + sheet.pkg.author : "")
                             + (sheet.pkg.size_kb ? "  \u00b7  " + Math.round(sheet.pkg.size_kb) + " KB" : ""))
                          : ""
                    color: Theme.colors.textSecondary
                    font.pixelSize: Theme.px(Theme.typography.caption, sheet.u)
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }
            }

            Rectangle {
                id: closeBtn
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                width: Theme.px(96, sheet.u)
                height: Theme.px(54, sheet.u)
                radius: Theme.px(Theme.spacing.buttonRadius, sheet.u)
                color: closeMouse.pressed ? Theme.colors.bgSurfacePressed : Theme.colors.bgSurfaceElevated
                border.width: 1
                border.color: Theme.colors.borderSubtle

                Label {
                    anchors.centerIn: parent
                    text: "Close"
                    color: Theme.colors.textPrimary
                    font.pixelSize: Theme.px(Theme.typography.caption, sheet.u)
                }
                MouseArea {
                    id: closeMouse
                    anchors.fill: parent
                    enabled: !sheet.busy
                    onClicked: sheet.closeRequested()
                }
            }
        }

        // Divider
        Rectangle {
            id: topDiv
            anchors { top: modalHeader.bottom; topMargin: Theme.px(14, sheet.u); left: parent.left; right: parent.right; leftMargin: Theme.px(24, sheet.u); rightMargin: Theme.px(24, sheet.u) }
            height: 1
            color: Theme.colors.divider
        }

        // Body content
        Quick.Flickable {
            id: bodyScroll
            anchors {
                top: topDiv.bottom
                topMargin: Theme.px(16, sheet.u)
                left: parent.left
                right: parent.right
                bottom: footerBar.top
                bottomMargin: Theme.px(14, sheet.u)
                leftMargin: Theme.px(24, sheet.u)
                rightMargin: Theme.px(24, sheet.u)
            }
            clip: true
            contentWidth: width
            contentHeight: bodyColumn.implicitHeight
            Column {
                id: bodyColumn
                width: bodyScroll.width
                spacing: Theme.px(14, sheet.u)

                // Compatibility badges row
                Flow {
                    width: parent.width
                    spacing: Theme.px(8, sheet.u)

                    Rectangle {
                        visible: !!(sheet.pkg && (sheet.pkg.source_id || sheet.pkg.official === false))
                        property bool externalRepo: !!(sheet.pkg && sheet.pkg.official === false)
                        width: sourceLabel.implicitWidth + Theme.px(18, sheet.u)
                        height: Theme.px(30, sheet.u)
                        radius: Theme.px(6, sheet.u)
                        color: externalRepo ? Theme.colors.warningSoft : Theme.colors.successSoft
                        Label {
                            id: sourceLabel
                            anchors.centerIn: parent
                            text: parent.externalRepo ? "3RD-PARTY" : "VERIFIED OFFICIAL"
                            color: parent.externalRepo ? Theme.colors.warning : Theme.colors.success
                            font.pixelSize: Theme.px(15, sheet.u)
                            font.bold: true
                        }
                    }
                    Repeater {
                        model: sheet.compatList()
                        Rectangle {
                            height: Theme.px(30, sheet.u)
                            width: badgeLbl.implicitWidth + Theme.px(18, sheet.u)
                            radius: Theme.px(6, sheet.u)
                            color: modelData.ok ? Theme.colors.infoSoft : Theme.colors.dangerSoft
                            border.width: 1
                            border.color: modelData.ok ? Theme.colors.info : Theme.colors.danger

                            Label {
                                id: badgeLbl
                                anchors.centerIn: parent
                                text: modelData.label
                                color: modelData.ok ? Theme.colors.info : Theme.colors.danger
                                font.pixelSize: Theme.px(Theme.typography.badge, sheet.u)
                                font.weight: Font.Bold
                            }
                        }
                    }

                    // Reboot required badge
                    Rectangle {
                        visible: !!(sheet.pkg && (sheet.pkg.requires_reboot || sheet.pkg.reboot_required || sheet.pkg.reboot_needed))
                        height: Theme.px(30, sheet.u)
                        width: rbLbl.implicitWidth + Theme.px(18, sheet.u)
                        radius: Theme.px(6, sheet.u)
                        color: Theme.colors.warningSoft
                        border.width: 1
                        border.color: Theme.colors.warning

                        Label {
                            id: rbLbl
                            anchors.centerIn: parent
                            text: "REBOOT REQUIRED"
                            color: Theme.colors.warning
                            font.pixelSize: Theme.px(Theme.typography.badge, sheet.u)
                            font.weight: Font.Bold
                        }
                    }
                }

                Rectangle {
                    visible: !!(sheet.pkg && sheet.pkg.official === false)
                    width: parent.width
                    height: trustText.implicitHeight + Theme.px(20, sheet.u)
                    color: Theme.colors.warningSoft
                    radius: Theme.px(8, sheet.u)
                    Label {
                        id: trustText
                        anchors.centerIn: parent
                        width: parent.width - Theme.px(24, sheet.u)
                        text: sheet.pkg ? "Third-party source: " + (sheet.pkg.source_name || sheet.pkg.source_id) + " — only install packages from maintainers you trust." : ""
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        color: Theme.colors.warning
                        font.pixelSize: Theme.px(18, sheet.u)
                    }
                }

                Label {
                    visible: sheet.isIncompatible
                    width: parent.width
                    wrapMode: Text.Wrap
                    color: Theme.colors.warning
                    text: (sheet.pkg && sheet.pkg.compat_reason) || "Incompatible firmware or hardware."
                }

                // Description
                Label {
                    width: parent.width
                    text: sheet.pkg ? (sheet.pkg.description || sheet.pkg.summary || "No description provided.") : ""
                    color: Theme.colors.textPrimary
                    font.pixelSize: Theme.px(Theme.typography.body, sheet.u)
                    wrapMode: Text.Wrap
                    lineHeight: 1.25
                }

                // Conflict warning banner
                Rectangle {
                    property var conflicts: sheet.activeConflicts()
                    visible: conflicts.length > 0
                    width: parent.width
                    height: conflictLbl.implicitHeight + Theme.px(20, sheet.u)
                    radius: Theme.px(8, sheet.u)
                    color: Theme.colors.warningSoft
                    border.width: 1
                    border.color: Theme.colors.warning

                    Label {
                        id: conflictLbl
                        anchors { fill: parent; margins: Theme.px(10, sheet.u) }
                        text: "Conflict warning: incompatible with installed package(s): " + parent.conflicts.join(", ")
                        color: Theme.colors.warning
                        font.pixelSize: Theme.px(Theme.typography.caption, sheet.u)
                        font.weight: Font.DemiBold
                        wrapMode: Text.Wrap
                    }
                }

                // Status feedback
                Label {
                    visible: sheet.statusMessage !== ""
                    width: parent.width
                    text: sheet.statusMessage
                    color: Theme.colors.accent
                    font.pixelSize: Theme.px(Theme.typography.caption, sheet.u)
                    wrapMode: Text.Wrap
                }
            }
        }

        // Footer action bar
        Rectangle {
            id: footerBar
            anchors { bottom: parent.bottom; left: parent.left; right: parent.right }
            height: Theme.px(92, sheet.u)
            color: Theme.colors.bgBase
            radius: panel.radius

            Rectangle {
                anchors { top: parent.top; left: parent.left; right: parent.right }
                height: 1
                color: Theme.colors.divider
            }

            Label {
                visible: sheet.busy
                anchors { left: parent.left; leftMargin: Theme.px(24, sheet.u); verticalCenter: parent.verticalCenter }
                text: "Processing request, please wait..."
                color: Theme.colors.accent
                font.pixelSize: Theme.px(Theme.typography.body, sheet.u)
            }

            Row {
                enabled: sheet.daemonOnline && !sheet.busy
                visible: !sheet.busy
                anchors { right: parent.right; rightMargin: Theme.px(24, sheet.u); verticalCenter: parent.verticalCenter }
                spacing: Theme.px(14, sheet.u)

                // Configure (if installed & has settings_schema)
                Rectangle {
                    visible: sheet.isInstalled && sheet.hasSettings
                    width: Theme.px(150, sheet.u)
                    height: Theme.px(60, sheet.u)
                    radius: Theme.px(Theme.spacing.buttonRadius, sheet.u)
                    color: cMouse.pressed ? Theme.colors.bgSurfacePressed : Theme.colors.bgSurfaceElevated
                    border.width: 1
                    border.color: Theme.colors.borderStrong

                    Label {
                        anchors.centerIn: parent
                        text: "Configure"
                        color: Theme.colors.textPrimary
                        font.pixelSize: Theme.px(Theme.typography.body, sheet.u)
                        font.weight: Font.DemiBold
                    }
                    MouseArea { id: cMouse; anchors.fill: parent; onClicked: sheet.configureRequested(sheet.pkg) }
                }

                // Remove (if installed)
                Rectangle {
                    visible: sheet.isInstalled
                    width: Theme.px(140, sheet.u)
                    height: Theme.px(60, sheet.u)
                    radius: Theme.px(Theme.spacing.buttonRadius, sheet.u)
                    color: rMouse.pressed ? Theme.colors.danger : Theme.colors.dangerSoft
                    border.width: 1
                    border.color: Theme.colors.danger

                    Label {
                        anchors.centerIn: parent
                        text: "Remove"
                        color: Theme.colors.textPrimary
                        font.pixelSize: Theme.px(Theme.typography.body, sheet.u)
                        font.weight: Font.DemiBold
                    }
                    MouseArea { id: rMouse; anchors.fill: parent; onClicked: sheet.removeRequested(sheet.pkg) }
                }

                // Install or Update primary CTA
                Rectangle {
                    opacity: pMouse.enabled ? 1 : 0.55
                    visible: !sheet.isInstalled || sheet.hasUpdate
                    width: Theme.px(sheet.isExample && !sheet.hasUpdate ? 200 : 176, sheet.u)
                    height: Theme.px(60, sheet.u)
                    radius: Theme.px(Theme.spacing.buttonRadius, sheet.u)
                    color: sheet.isExample && !sheet.hasUpdate
                           ? Theme.colors.bgSurfaceElevated
                           : (pMouse.pressed ? Theme.colors.accentPressed : Theme.colors.accent)
                    border.width: sheet.isExample && !sheet.hasUpdate ? 1 : 0
                    border.color: Theme.colors.borderSubtle

                    Label {
                        anchors.centerIn: parent
                        text: sheet.hasUpdate ? "Update" : (sheet.isExample ? "EXAMPLE ONLY" : "Install")
                        color: sheet.isExample && !sheet.hasUpdate ? Theme.colors.textMuted : Theme.colors.bgBase
                        font.pixelSize: Theme.px(Theme.typography.body, sheet.u)
                        font.weight: Font.Bold
                    }
                    MouseArea {
                        id: pMouse
                        anchors.fill: parent
                        enabled: sheet.daemonOnline && !sheet.busy && !sheet.isExample && !sheet.isIncompatible &&
                                 !sheet.isQuarantined && sheet.activeConflicts().length === 0
                        onClicked: {
                            if (sheet.hasUpdate) sheet.updateRequested(sheet.pkg)
                            else sheet.installRequested(sheet.pkg)
                        }
                    }
                }
            }
        }
    }
}
