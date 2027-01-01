import QtQuick 2.0
import QtQuick 2.0 as Quick
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: sheet
    anchors.fill: parent
    visible: open
    property bool open: false
    property bool busy: false
    property bool daemonOnline: false
    property bool isOnline: true
    property string errorMessage: ""
    property string invalidationMessage: ""
    property var previewData: null
    property bool fingerprintConfirmed: false
    property bool unsignedConfirmed: false
    property bool showPem: false
    property string pemText: ""
    property real u: 1
    property string urlText: "https://github.com/"

    readonly property bool previewOpen: !!(previewData && previewData.preview_token && String(previewData.preview_token) !== "")
    readonly property bool previewVerified: !!(previewData && previewData.verified === true && previewData.browse_only !== true &&
        previewData.unsigned !== true && previewData.trusted_unsigned !== true && previewData.key_changed !== true &&
        previewData.signature_verified !== false && previewData.error_code !== "bad_signature" && previewData.error_code !== "key_changed" &&
        (previewData.signature_status === undefined || previewData.signature_status === null ||
         String(previewData.signature_status).toLowerCase() === "verified" || String(previewData.signature_status).toLowerCase() === "valid"))
    readonly property bool previewUnsigned: previewOpen && !previewVerified
    readonly property bool previewThirdParty: !previewData || previewData.official !== true
    readonly property bool previewExisting: !!(previewData && (previewData.existing === true || previewData.reapprove === true ||
        previewData.reapproval === true || previewData.already_configured === true || previewData.existing_source === true))
    readonly property bool previewInstallAllowed: !!(previewData && previewData.install_allowed === true)
    readonly property bool previewTrustedUnsigned: !!(previewData && previewData.trusted_unsigned === true)
    readonly property bool previewSignatureFailure: !!(previewData && (previewData.key_changed === true ||
        previewData.error_code === "key_changed" || previewData.error_code === "bad_signature" ||
        (previewData.signature_status !== undefined && previewData.signature_status !== null &&
         (String(previewData.signature_status).toLowerCase() === "invalid" || String(previewData.signature_status).toLowerCase() === "bad" ||
          String(previewData.signature_status).toLowerCase() === "failed" || String(previewData.signature_status).toLowerCase() === "error"))))
    readonly property bool previewNeedsTrust: previewUnsigned && previewThirdParty && !previewSignatureFailure &&
        !previewTrustedUnsigned && !previewInstallAllowed
    readonly property string previewName: previewData && previewData.name ? String(previewData.name) : ""
    readonly property string previewUrl: previewData && previewData.url ? String(previewData.url) : ""
    readonly property string previewCount: previewData && previewData.count !== undefined && previewData.count !== null ? String(previewData.count) : "0"
    readonly property string previewFingerprint: previewData && previewData.fingerprint ? String(previewData.fingerprint) : ""
    readonly property string errorBannerText: errorMessage !== "" ? errorMessage : invalidationMessage
    // In the unverified case the primary button itself ("Add Source Anyway") is the single explicit confirmation.
    readonly property bool primaryEnabled: previewOpen ? (!busy && daemonOnline && !previewSignatureFailure) : (urlText !== "" && urlText !== "https://github.com/" && !busy && daemonOnline)

    signal closeRequested()
    signal submitRequested(string url)
    signal previewRequested(string url, string pem)
    signal confirmRequested(string url, string token, string fingerprint, string pem)
    signal previewCleared()

    onOpenChanged: {
        if (open) {
            errorMessage = ""
            invalidationMessage = ""
            fingerprintConfirmed = false
            unsignedConfirmed = false
            showPem = false
            pemText = ""
        }
    }
    onPreviewDataChanged: {
        if (previewData) {
            errorMessage = ""
            invalidationMessage = ""
            fingerprintConfirmed = false
            unsignedConfirmed = false
            showPem = false
        }
    }

    function enterKey(key) {
        errorMessage = ""
        if (key === "Clear") urlText = ""
        else if (key === "⌫") urlText = urlText.slice(0, -1)
        else if (key === "https://") urlText = key
        else if (key === "github.com/" || key === "raw.githubusercontent.com/") urlText = "https://" + key
        else urlText += key
    }

    function trimValue(value) {
        return String(value === null || value === undefined ? "" : value).replace(/^\s+|\s+$/g, "")
    }

    function pasteUrl() {
        try {
            urlInput.forceActiveFocus()
            urlInput.paste()
            urlText = urlInput.text
        } catch (e) {}
    }

    function openPemEditor() {
        showPem = true
        errorMessage = ""
        pemInput.text = pemText
        pemInput.forceActiveFocus()
    }

    function closePemEditor() {
        showPem = false
        errorMessage = ""
        if (!previewOpen) showInput()
    }

    function showInput() {
        previewCleared()
    }

    function requestPreview() {
        errorMessage = ""
        invalidationMessage = ""
        var pem = trimValue(pemText)
        if (pem !== "") previewRequested(trimValue(urlText), pem)
        else previewRequested(trimValue(urlText), "")
    }

    function openWithUrl(url, autoPreview) {
        var value = trimValue(url)
        urlText = value
        errorMessage = ""
        invalidationMessage = ""
        fingerprintConfirmed = false
        unsignedConfirmed = false
        showPem = false
        pemText = ""
        if (autoPreview === true && value !== "" && daemonOnline && !busy) {
            requestPreview()
            return true
        }
        return value !== ""
    }

    // Explicit, one-tap acknowledgement for an unverified source (replaces the old trust toggle).
    function confirmUnverified() {
        if (!previewOpen || previewSignatureFailure || busy || !daemonOnline) return
        unsignedConfirmed = true
        confirmPreview()
    }

    function primaryClicked() {
        if (previewNeedsTrust) confirmUnverified()
        else confirmPreview()
    }

    function statusText() {
        if (previewVerified) return "Verified publisher"
        if (previewSignatureFailure) return "Verification failed"
        return "Not verified"
    }

    function explanationText() {
        if (previewSignatureFailure)
            return "Nactopus could not confirm this source is genuine. It may have been changed or tampered with, so it can't be added."
        if (previewVerified)
            return "Nactopus confirmed this source comes from its publisher. Apps you install from it can make changes to your system."
        if (previewNeedsTrust)
            return "Nactopus can't confirm who published this source. Apps from it can make changes to your system and could cause problems. Only add it if you know and trust where it came from."
        return "You have already approved this source. Apps from it can make changes to your system."
    }

    function confirmPreview() {
        if (!previewOpen) return
        if (previewSignatureFailure) return
        if (previewNeedsTrust && !unsignedConfirmed) return
        errorMessage = ""
        confirmRequested(trimValue(urlText), String(previewData.preview_token || ""),
                         previewFingerprint, trimValue(pemText))
        submitRequested(trimValue(urlText))
    }

    function primaryText() {
        if (busy) return "Checking..."
        if (previewOpen) {
            if (previewSignatureFailure) return "Can't Add Source"
            if (previewNeedsTrust) return previewExisting ? "Approve Anyway" : "Add Source Anyway"
            if (!previewVerified) return previewExisting ? "Reapprove" : "Add Source"
            return "Add Source"
        }
        return "Check Source"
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
            anchors { left: arrow.right; leftMargin: Theme.ambiance(Style, "global_margin_4", 24); right: parent.right; rightMargin: 24 * u; verticalCenter: parent.verticalCenter }
            color: Theme.ambiance(Style, "global_header_font_color", "#FFFFFF")
            font.capitalization: Theme.ambiance(Style, "global_header_font_capitalize", Font.MixedCase)
            font.family: Theme.ambiance(Style, "global_header_font_family", "Peugeot")
            font.pixelSize: Theme.ambiance(Style, "global_header_font_size", 34 * u)
            font.weight: Font.Light
            textFormat: Text.PlainText
            elide: Text.ElideRight
            maximumLineCount: 1
            text: sheet.showPem ? "Add Source · Advanced" : sheet.previewOpen ? "Check Before Adding" : "Add Source"
        }
        Rectangle {
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: Theme.ambiance(Style, "global_header_bottom_line_height", 2)
            color: Theme.ambiance(Style, "global_header_bottom_line_color", "#2EA8E6")
        }
    }
    NacText {
        id: errorBanner
        anchors { top: header.bottom; left: parent.left; right: parent.right; leftMargin: 24 * u; rightMargin: 24 * u }
        height: visible ? 68 * u : 0
        visible: sheet.errorBannerText !== ""
        size: 24 * u
        wrapMode: Text.Wrap
        maximumLineCount: 3
        color: Theme.ambiance(Style, "color_orange", "#F59E0B")
        text: sheet.errorBannerText
    }
    NacText {
        id: inputHint
        anchors { top: errorBanner.bottom; topMargin: 8 * u; left: parent.left; right: parent.right; leftMargin: 24 * u; rightMargin: 24 * u }
        visible: !sheet.showPem && !sheet.previewOpen
        height: visible ? implicitHeight : 0
        size: 24 * u
        color: Theme.ambiance(Style, "color_info", "#A8B5C2")
        elide: Text.ElideRight
        text: "Type or paste the source web address, then tap Check Source."
    }
    Rectangle {
        id: inputBox
        anchors { top: inputHint.bottom; left: parent.left; right: parent.right; margins: 12 * u }
        height: 64 * u
        visible: !sheet.showPem && !sheet.previewOpen
        color: "transparent"
        border.color: Theme.ambiance(Style, "color_3", "#334155")
        NacText {
            anchors { fill: parent; margins: 10 * u }
            verticalAlignment: Text.AlignVCenter
            size: 32 * u
            textFormat: Text.PlainText
            elide: Text.ElideLeft
            text: sheet.urlText
        }
        Quick.TextInput {
            id: urlInput
            anchors { fill: parent; margins: 10 * u }
            text: sheet.urlText
            color: "transparent"
            selectionColor: Theme.ambiance(Style, "global_button_background_color_down", "#1E3A5F")
            font.pixelSize: Math.max(8, Math.round(32 * sheet.u))
            clip: true
            activeFocusOnPress: true
            onTextChanged: if (text !== sheet.urlText) sheet.urlText = text
        }
    }
    Column {
        id: keyboard
        anchors { top: inputBox.bottom; bottom: actions.top; left: parent.left; right: parent.right; margins: 10 * u }
        visible: !sheet.showPem && !sheet.previewOpen
        enabled: !sheet.busy
        Repeater {
            model: ["1234567890".split(""), "qwertyuiop".split(""), "asdfghjkl-_".split(""), "zxcvbnm./:".split(""), ["https://", "github.com/", "raw.githubusercontent.com/", "/index.json", "⌫"]]
            Row {
                id: keyRow
                property var keys: modelData
                width: keyboard.width
                height: Math.max(Theme.px(50, sheet.u), keyboard.height / 5)
                Repeater {
                    model: keyRow.keys
                    Rectangle {
                        width: keyRow.width / keyRow.keys.length
                        height: keyRow.height
                        color: touch.pressed ? Theme.ambiance(Style, "global_button_background_color_down", "#1E3A5F") : "transparent"
                        NacText {
                            anchors.centerIn: parent
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            size: modelData.length > 10 ? 22 * sheet.u : 30 * sheet.u
                            text: modelData === "raw.githubusercontent.com/" ? "GitHub Raw" : modelData
                        }
                        MouseArea { id: touch; anchors.fill: parent; onClicked: sheet.enterKey(modelData) }
                    }
                }
            }
        }
    }
    Item {
        id: pemPanel
        anchors { top: errorBanner.bottom; bottom: actions.top; left: parent.left; right: parent.right; margins: 24 * u }
        visible: sheet.showPem
        NacText {
            id: pemLabel
            anchors { top: parent.top; left: parent.left; right: parent.right }
            size: 28 * u
            wrapMode: Text.Wrap
            maximumLineCount: 3
            text: "Only needed if a publisher gave you a verification code to paste. Most sources don't need this. Paste it below, then tap Check Source."
        }
        Rectangle {
            anchors { top: pemLabel.bottom; topMargin: 10 * u; bottom: parent.bottom; left: parent.left; right: parent.right }
            color: "transparent"
            border.color: Theme.ambiance(Style, "color_3", "#334155")
            Quick.TextEdit {
                id: pemInput
                anchors { fill: parent; margins: 10 * u }
                color: Theme.ambiance(Style, "global_header_font_color", "#FFFFFF")
                selectionColor: Theme.ambiance(Style, "global_button_background_color_down", "#1E3A5F")
                font.pixelSize: Math.max(8, Math.round(20 * sheet.u))
                textFormat: TextEdit.PlainText
                wrapMode: TextEdit.Wrap
                selectByMouse: true
                activeFocusOnPress: true
                onTextChanged: sheet.pemText = text
            }
        }
    }
    Quick.Flickable {
        id: previewPanel
        anchors { top: errorBanner.bottom; topMargin: 8 * u; bottom: actions.top; left: parent.left; right: parent.right; leftMargin: 24 * u; rightMargin: 120 * u }
        visible: !sheet.showPem && sheet.previewOpen
        clip: true
        contentHeight: previewBody.height + 20 * u
        boundsBehavior: Quick.Flickable.StopAtBounds
        Column {
            id: previewBody
            width: previewPanel.width
            spacing: 16 * u
            NacText {
                width: parent.width; size: 36 * u
                text: sheet.previewName || "Source"
            }
            NacText {
                width: parent.width; size: 23 * u
                color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                elide: Text.ElideMiddle
                text: sheet.previewUrl
            }
            NacText {
                width: parent.width; size: 27 * u
                text: sheet.previewCount + (sheet.previewCount === "1" ? " package" : " packages")
            }
            Rectangle { width: parent.width; height: 2 * u; color: Theme.ambiance(Style, "color_1", "#2EA8E6"); opacity: 0.45 }
            NacText {
                width: parent.width; size: 30 * u
                text: sheet.statusText()
                color: sheet.previewVerified ? Theme.ambiance(Style, "color_white", "#FFFFFF") : Theme.ambiance(Style, "color_orange", "#F59E0B")
            }
            NacText {
                width: parent.width; size: 26 * u
                wrapMode: Text.Wrap; maximumLineCount: 4
                text: sheet.explanationText()
            }
            NacText {
                visible: sheet.previewNeedsTrust
                width: parent.width; size: 24 * u
                wrapMode: Text.Wrap; maximumLineCount: 2
                color: Theme.ambiance(Style, "color_info", "#A8B5C2")
                text: "Not sure? Tap Back. You can add it later."
            }
        }
    }

    NacScroller {
        list: previewPanel
        line: 84 * u
        anchors { top: previewPanel.top; bottom: previewPanel.bottom; right: parent.right }
        width: 110 * u
        visible: previewPanel.visible
    }
    Rectangle { width: parent.width; height: 2; anchors.bottom: actions.top; color: Theme.ambiance(Style, "color_1", "#2EA8E6") }
    Row {
        id: actions
        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter }
        height: 84 * u
        spacing: 8 * u
        Row {
            visible: !sheet.showPem && !sheet.previewOpen
            spacing: 8 * sheet.u
            LabelButton { width: 140 * sheet.u; height: actions.height; text: "Clear"; onClicked: sheet.enterKey("Clear") }
            LabelButton { width: 150 * sheet.u; height: actions.height; text: "Paste"; enabled: !sheet.busy; onClicked: sheet.pasteUrl() }
            LabelButton { width: 260 * sheet.u; height: actions.height; text: "Advanced"; enabled: !sheet.busy; onClicked: sheet.openPemEditor() }
            LabelButton {
                width: 360 * sheet.u; height: actions.height
                text: sheet.busy ? "Checking..." : "Check Source"
                enabled: sheet.primaryEnabled
                onClicked: sheet.requestPreview()
            }
        }
        Row {
            visible: sheet.showPem
            spacing: 8 * sheet.u
            LabelButton { width: 180 * sheet.u; height: actions.height; text: "Back"; enabled: !sheet.busy; onClicked: sheet.closePemEditor() }
            LabelButton {
                width: 360 * sheet.u; height: actions.height
                text: sheet.busy ? "Checking..." : "Check Source"
                enabled: sheet.primaryEnabled
                onClicked: sheet.requestPreview()
            }
        }
        Row {
            visible: !sheet.showPem && sheet.previewOpen
            spacing: 8 * sheet.u
            LabelButton { width: 250 * sheet.u; height: actions.height; text: "Back"; enabled: !sheet.busy; onClicked: sheet.showInput() }
            LabelButton {
                width: 420 * sheet.u; height: actions.height
                text: sheet.primaryText()
                enabled: sheet.primaryEnabled
                onClicked: sheet.primaryClicked()
            }
        }
    }
}
