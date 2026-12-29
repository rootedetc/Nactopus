import QtQuick 2.0
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: card

    property var pkg: ({})            // Package object from state.json
    property real u: 1
    property string mode: "store"     // "store" or "manage"
    property string viewMode: "list"
    property bool daemonOnline: true
    readonly property bool isQuarantined: !!pkg.quarantined
    property bool busy: false
    property string jobState: ""      // "" | "queued" | "active"
    property real jobPercent: 0
    property string jobPhase: ""
    property var mediaCache: ({})
    property var deviceInfo: ({})

    signal clicked(var pkg)
    signal toggleEnabled(string pkgId, bool enabled)
    signal configureRequested(var pkg)
    signal removeRequested(var pkg)

    readonly property bool isInstalled: !!pkg.installed
    readonly property bool hasUpdate: !!pkg.update_available
    readonly property bool isEnabled: pkg.enabled !== false
    readonly property bool needsReboot: !!pkg.reboot_needed
    readonly property bool hasSettings: !!(pkg.settings_schema && pkg.settings_schema.length > 0)
    readonly property string resolvedIconSource: resolveIcon(pkg)
    readonly property bool isActiveJob: jobState === "active"
    readonly property bool isQueuedJob: jobState === "queued"
    readonly property int clampedPercent: Math.max(0, Math.min(100, Math.round(jobPercent || 0)))

    property bool compatible: true
    readonly property bool managing: mode === "manage"
    readonly property string origin: pkg.official === false ? (pkg.source_name || pkg.source_id || "3RD-PARTY") : "OFFICIAL ✓"

    function resolveIcon(item) {
        var path = String(item.icon || "")
        if (path.indexOf("file://") === 0 || path.indexOf("../") === 0) return path
        return Theme.cachedMedia(mediaCache, item.icon_url || path)
    }

    MouseArea {
        id: touch
        anchors { left: parent.left; right: controls.left; top: parent.top; bottom: parent.bottom }
        onClicked: card.clicked(card.pkg)
        Rectangle { anchors.fill: parent; visible: touch.pressed; color: Theme.ambiance(Style, "global_button_background_color_down", "#1E3A5F") }
    }
    Image {
        id: artwork
        anchors.verticalCenter: parent.verticalCenter
        width: visible ? 56 * u : 0
        height: width
        visible: !card.managing && card.resolvedIconSource !== ""
        source: card.resolvedIconSource
        asynchronous: true
        cache: false
        fillMode: Image.PreserveAspectFit
    }
    Column {
        anchors { left: artwork.right; leftMargin: artwork.visible ? 16 * u : 0; right: controls.left; verticalCenter: parent.verticalCenter }
        NacText { width: parent.width; size: 34 * u; textFormat: Text.PlainText; text: card.pkg.name || card.pkg.id || "" }
        NacText {
            width: parent.width
            size: 24 * u
            color: card.isQuarantined || !card.compatible || card.needsReboot ? Theme.ambiance(Style, "color_orange", "#F59E0B") : Theme.ambiance(Style, "color_info", "#A8B5C2")
            text: (card.pkg.version || "") + "  ·  " + card.origin + "  ·  " +
                  (card.isQuarantined ? "QUARANTINED" : !card.compatible ? "Incompatible" :
                   card.managing ? (card.isEnabled ? "Enabled" : "Disabled") :
                   (card.pkg.category || "") + "  " + (card.pkg.summary || card.pkg.description || "")) +
                  (card.needsReboot ? "  ·  Reboot required" : "")
        }
    }
    Row {
        id: controls
        anchors { right: parent.right; verticalCenter: parent.verticalCenter }
        height: parent.height
        spacing: 10 * u
        ToggleSwitch {
            visible: card.managing
            anchors.verticalCenter: parent.verticalCenter
            checkable: false
            checked: card.isEnabled
            enabled: card.daemonOnline && !card.busy && !card.jobState
            onClicked: card.toggleEnabled(card.pkg.id, !card.isEnabled)
        }
        LabelButton {
            visible: !card.managing || card.hasSettings
            width: 190 * u; height: parent.height
            text: card.managing ? "Settings" : card.isActiveJob ? card.clampedPercent + "%" :
                  card.isQueuedJob ? "Queued" : card.pkg.example ? "Example" :
                  card.hasUpdate ? "Update" : card.isInstalled ? "Installed" : "Install"
            onClicked: if (card.managing) card.configureRequested(card.pkg); else card.clicked(card.pkg)
        }
        VerticalSeparator { anchors.verticalCenter: parent.verticalCenter; height: 60 * u }
        IconButton {
            width: 110 * u; height: parent.height
            iconSource: "0079_N73Information_Little"
            onClicked: card.clicked(card.pkg)
        }
    }
    Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.ambiance(Style, "color_3", "#334155") }
}
