// Touch-friendly package card for both Store (grid) and Manage (list) views.
import QtQuick 2.0
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: card

    property var pkg: ({})            // Package object from state.json
    property real u: 1
    property string mode: "store"     // "store" or "manage"
    property bool daemonOnline: true
    readonly property bool isQuarantined: !!pkg.quarantined
    property bool busy: false

    signal clicked(var pkg)
    signal toggleEnabled(string pkgId, bool enabled)
    signal configureRequested(var pkg)
    signal removeRequested(var pkg)

    readonly property bool isInstalled: !!pkg.installed
    readonly property bool hasUpdate: !!pkg.update_available
    readonly property bool isEnabled: pkg.enabled !== false
    readonly property bool needsReboot: !!pkg.reboot_needed
    readonly property bool hasSettings: !!(pkg.settings_schema && pkg.settings_schema.length > 0)

    function resolveIcon(iconPath) {
        if (!iconPath) return "../assets/nactopus-logo.png"
        var s = String(iconPath)
        if (s.indexOf("file://") === 0 || s.indexOf("http://") === 0 || s.indexOf("https://") === 0 || s.indexOf("../") === 0)
            return s
        return "../assets/nactopus-logo.png"
    }

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: Theme.px(Theme.spacing.cardRadius, card.u)
        color: touchArea.pressed && card.mode === "store"
               ? Theme.colors.bgSurfacePressed
               : Theme.colors.bgSurface
        border.width: Math.max(1, Math.round(1.5 * card.u))
        border.color: card.hasUpdate
                      ? Theme.colors.accent
                      : (card.needsReboot ? Theme.colors.warning : Theme.colors.borderSubtle)

        // Subtle top accent bar for installed or update-ready cards in Store mode
        Rectangle {
            visible: card.mode === "store" && (card.isInstalled || card.hasUpdate)
            anchors { top: parent.top; left: parent.left; right: parent.right }
            height: Math.max(2, Math.round(3 * card.u))
            radius: bg.radius
            color: card.hasUpdate ? Theme.colors.accent : Theme.colors.success
        }
    }

    // Whole-card tap target in Store mode (or left info area in Manage mode)
    MouseArea {
        id: touchArea
        anchors.fill: parent
        enabled: card.mode === "store" && !card.busy && card.daemonOnline
        onClicked: card.clicked(card.pkg)
    }

    // ==================== STORE CARD LAYOUT ====================
    Item {
        visible: card.mode === "store"
        anchors { fill: parent; margins: Theme.px(Theme.spacing.md, card.u) }

        // Top row: icon + title/version + status pill
        Row {
            id: topRow
            anchors { top: parent.top; left: parent.left; right: parent.right }
            spacing: Theme.px(12, card.u)

            // Package icon container
            Rectangle {
                width: Theme.px(52, card.u)
                height: Theme.px(52, card.u)
                radius: Theme.px(10, card.u)
                color: Theme.colors.bgSurfaceElevated
                border.width: 1
                border.color: Theme.colors.borderSubtle

                Image {
                    anchors { fill: parent; margins: Theme.px(6, card.u) }
                    source: card.resolveIcon(card.pkg.icon)
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                }
            }

            Column {
                width: parent.width - Theme.px(64, card.u)
                spacing: Theme.px(3, card.u)
                anchors.verticalCenter: parent.verticalCenter

                Label {
                    width: parent.width
                    text: card.pkg.name || card.pkg.id || "Unknown Package"
                    color: Theme.colors.textPrimary
                    font.pixelSize: Theme.px(Theme.typography.h3, card.u)
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }

                Label {
                    width: parent.width
                    text: "v" + (card.pkg.version || "0.0.0") + (card.pkg.author ? "  \u00b7  " + card.pkg.author : "")
                    color: Theme.colors.textSecondary
                    font.pixelSize: Theme.px(Theme.typography.caption, card.u)
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }
            }
        }

        // Short summary
        Label {
            anchors {
                top: topRow.bottom
                topMargin: Theme.px(10, card.u)
                left: parent.left
                right: parent.right
                bottom: badgeRow.top
                bottomMargin: Theme.px(8, card.u)
            }
            text: card.pkg.summary || card.pkg.description || ""
            color: Theme.colors.textSecondary
            font.pixelSize: Theme.px(Theme.typography.caption, card.u)
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
        }

        // Bottom row: category badge + installed/update badge
        Row {
            id: badgeRow
            anchors { bottom: parent.bottom; left: parent.left; right: parent.right }
            spacing: Theme.px(8, card.u)

            Rectangle {
                visible: !!card.pkg.source_id || card.pkg.official === false
                height: Theme.px(28, card.u)
                width: Math.min(originText.implicitWidth + Theme.px(16, card.u), badgeRow.width * 0.34)
                radius: Theme.px(6, card.u)
                color: card.pkg.official === false ? Theme.colors.warningSoft : Theme.colors.successSoft
                Label {
                    id: originText
                    anchors.centerIn: parent
                    width: Math.max(0, parent.width - Theme.px(16, card.u))
                    text: card.pkg.official === false ? (card.pkg.source_name || card.pkg.source_id) : "OFFICIAL \u2713"
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    font.pixelSize: Theme.px(15, card.u)
                    font.bold: true
                    color: card.pkg.official === false ? Theme.colors.warning : Theme.colors.success
                }
            }

            // Category badge
            Rectangle {
                visible: !!card.pkg.category
                height: Theme.px(28, card.u)
                width: catLabel.implicitWidth + Theme.px(16, card.u)
                radius: Theme.px(Theme.spacing.badgeRadius, card.u)
                color: Theme.categoryBg(card.pkg.category)

                Label {
                    id: catLabel
                    anchors.centerIn: parent
                    text: (card.pkg.category || "").toUpperCase()
                    color: Theme.categoryColor(card.pkg.category)
                    font.pixelSize: Theme.px(Theme.typography.badge, card.u)
                    font.weight: Font.Bold
                }
            }

            // Installed / Update badge
            Rectangle {
                visible: card.isInstalled || card.hasUpdate
                height: Theme.px(28, card.u)
                width: statusLabel.implicitWidth + Theme.px(16, card.u)
                radius: Theme.px(Theme.spacing.badgeRadius, card.u)
                color: card.hasUpdate ? Theme.colors.accentSoft : Theme.colors.successSoft

                Label {
                    id: statusLabel
                    anchors.centerIn: parent
                    text: card.hasUpdate ? "UPDATE" : "INSTALLED"
                    color: card.hasUpdate ? Theme.colors.accent : Theme.colors.success
                    font.pixelSize: Theme.px(Theme.typography.badge, card.u)
                    font.weight: Font.Bold
                }
            }
        }
    }

    // ==================== MANAGE ROW LAYOUT ====================
    Item {
        visible: card.mode === "manage"
        anchors { fill: parent; leftMargin: Theme.px(18, card.u); rightMargin: Theme.px(18, card.u) }

        // Left clickable info region (opens detail sheet)
        MouseArea {
            anchors { top: parent.top; bottom: parent.bottom; left: parent.left; right: manageControls.left }
            enabled: !card.busy && card.daemonOnline
            onClicked: card.clicked(card.pkg)
        }

        Row {
            anchors { left: parent.left; right: manageControls.left; rightMargin: Theme.px(12, card.u); verticalCenter: parent.verticalCenter }
            spacing: Theme.px(14, card.u)

            Rectangle {
                width: Theme.px(54, card.u)
                height: Theme.px(54, card.u)
                radius: Theme.px(10, card.u)
                color: Theme.colors.bgSurfaceElevated
                anchors.verticalCenter: parent.verticalCenter

                Image {
                    anchors { fill: parent; margins: Theme.px(6, card.u) }
                    source: card.resolveIcon(card.pkg.icon)
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                }
            }

            Column {
                width: parent.width - Theme.px(68, card.u)
                spacing: Theme.px(4, card.u)
                anchors.verticalCenter: parent.verticalCenter

                Row {
                    spacing: Theme.px(10, card.u)
                    width: parent.width

                    Label {
                        width: Math.max(0, parent.width - (card.isQuarantined ? quarantineLbl.implicitWidth + Theme.px(24, card.u) : 0)
                                        - (card.needsReboot ? rebootLbl.implicitWidth + Theme.px(24, card.u) : 0))
                        text: card.pkg.name || card.pkg.id || "Unknown"
                        color: card.isEnabled ? Theme.colors.textPrimary : Theme.colors.textMuted
                        font.pixelSize: Theme.px(Theme.typography.h3, card.u)
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                        maximumLineCount: 1
                    }

                    // Quarantine indicator pill
                    Rectangle {
                        visible: card.isQuarantined
                        height: Theme.px(24, card.u)
                        width: quarantineLbl.implicitWidth + Theme.px(14, card.u)
                        radius: Theme.px(6, card.u)
                        color: Theme.colors.dangerSoft
                        anchors.verticalCenter: parent.verticalCenter

                        Label {
                            id: quarantineLbl
                            anchors.centerIn: parent
                            text: "QUARANTINED"
                            color: Theme.colors.danger
                            font.pixelSize: Theme.px(13, card.u)
                            font.weight: Font.Bold
                        }
                    }
                    // Reboot-needed indicator pill
                    Rectangle {
                        visible: card.needsReboot
                        height: Theme.px(24, card.u)
                        width: rebootLbl.implicitWidth + Theme.px(14, card.u)
                        radius: Theme.px(6, card.u)
                        color: Theme.colors.warningSoft
                        anchors.verticalCenter: parent.verticalCenter

                        Label {
                            id: rebootLbl
                            anchors.centerIn: parent
                            text: "REBOOT NEEDED"
                            color: Theme.colors.warning
                            font.pixelSize: Theme.px(13, card.u)
                            font.weight: Font.Bold
                        }
                    }
                }

                Label {
                    width: parent.width
                    text: "v" + (card.pkg.version || "0.0.0")
                          + (card.pkg.official === false ? "  ·  " + (card.pkg.source_name || card.pkg.source_id) : "")
                          + (card.pkg.category ? "  \u00b7  " + card.pkg.category : "")
                          + (card.busy ? "  \u00b7  Working..." : (card.isEnabled ? "  \u00b7  Active" : "  \u00b7  Disabled"))
                    color: card.busy ? Theme.colors.accent : Theme.colors.textSecondary
                    font.pixelSize: Theme.px(Theme.typography.caption, card.u)
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }
            }
        }

        // Right controls: Enable/Disable ToggleSwitch, Configure button, Remove button
        Row {
            id: manageControls
            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
            spacing: Theme.px(12, card.u)

            ToggleSwitch {
                anchors.verticalCenter: parent.verticalCenter
                checkable: false
                enabled: !card.busy && card.daemonOnline && !card.isQuarantined
                checked: card.isEnabled
                onClicked: card.toggleEnabled(card.pkg.id, !card.isEnabled)
            }

            // Configure button (shown when tweak has settings_schema)
            Rectangle {
                visible: card.hasSettings
                width: Theme.px(126, card.u)
                height: Theme.px(60, card.u)
                radius: Theme.px(Theme.spacing.buttonRadius, card.u)
                color: cfgMouse.pressed ? Theme.colors.accentPressed : Theme.colors.accentSoft
                border.width: 1
                border.color: Theme.colors.accent
                anchors.verticalCenter: parent.verticalCenter

                Label {
                    anchors.centerIn: parent
                    text: "Configure"
                    color: Theme.colors.textPrimary
                    font.pixelSize: Theme.px(Theme.typography.caption, card.u)
                    font.weight: Font.DemiBold
                }
                MouseArea {
                    id: cfgMouse
                    anchors.fill: parent
                    enabled: !card.busy && card.daemonOnline
                    onClicked: card.configureRequested(card.pkg)
                }
            }

            // Remove button
            Rectangle {
                width: Theme.px(108, card.u)
                height: Theme.px(60, card.u)
                radius: Theme.px(Theme.spacing.buttonRadius, card.u)
                color: rmMouse.pressed ? Theme.colors.danger : Theme.colors.dangerSoft
                border.width: 1
                border.color: Theme.colors.danger
                anchors.verticalCenter: parent.verticalCenter

                Label {
                    anchors.centerIn: parent
                    text: "Remove"
                    color: Theme.colors.textPrimary
                    font.pixelSize: Theme.px(Theme.typography.caption, card.u)
                    font.weight: Font.DemiBold
                }
                MouseArea {
                    id: rmMouse
                    anchors.fill: parent
                    enabled: !card.busy && card.daemonOnline
                    onClicked: card.removeRequested(card.pkg)
                }
            }
        }
    }
}
