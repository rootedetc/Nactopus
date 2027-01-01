// Plug-and-play dynamic settings view rendered from a tweak's settings_schema.
// Supports native NAC ToggleSwitch ("toggle"/"bool"), Slider ("slider"/"range"),
// and segmented option selector ("select"/"choice").
import QtQuick 2.0
import QtQuick 2.0 as Quick
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: view
    anchors.fill: parent
    visible: pkg !== null

    property var pkg: null
    property real u: height > 0 ? height / 631 : 1
    property var draftValues: ({})
    property string loadedPkgId: ""
    property int draftRevision: 0
    property bool dirty: false
    property bool busy: false
    property bool daemonOnline: true
    property string feedback: ""
    property var resetKeys: []
    property bool resetApproved: false
    readonly property bool resetPending: resetKeys.length > 0
    readonly property string resetNotice: resetMessage()

    signal backRequested()
    signal saveRequested(string pkgId, var values, int revision)

    function schemaFields() {
        var schema = (pkg && pkg.settings_schema) ? pkg.settings_schema : []
        var fields = []
        if (!Array.isArray(schema)) return fields
        for (var i = 0; i < schema.length; i++) {
            var field = schema[i]
            if (!field || typeof field !== "object" || Array.isArray(field)) continue
            if (typeof field.key !== "string" || field.key.replace(/^\s+|\s+$/g, "") === "") continue
            // An omitted type retains the historical toggle default; malformed types are ignored.
            if (field.type !== undefined && typeof field.type !== "string") continue
            if (field.type !== undefined) {
                var normalized = field.type.replace(/^\s+|\s+$/g, "").toLowerCase()
                if (normalized !== "toggle" && normalized !== "bool" && normalized !== "slider" &&
                    normalized !== "range" && normalized !== "select" && normalized !== "choice") continue
            }
            fields.push(field)
        }
        return fields
    }

    function fieldType(field) {
        if (!field || typeof field.type !== "string") return "toggle"
        var type = field.type.replace(/^\s+|\s+$/g, "").toLowerCase()
        return type || "toggle"
    }

    function isInteger(value) {
        return typeof value === "number" && isFinite(value) && Math.floor(value) === value
    }

    function settingValueValid(field, value) {
        if (!field || typeof field !== "object") return false
        // Historical schemas without a type keep their existing value for compatibility.
        if (field.type === undefined) return true
        var type = fieldType(field)
        if (type === "toggle" || type === "bool") return typeof value === "boolean"
        if (type === "slider" || type === "range") {
            if (!isInteger(field.min) || !isInteger(field.max) || !isInteger(field.step)) return false
            if (field.step <= 0 || field.min > field.max) return false
            if (!isInteger(value)) return false
            if (value < field.min || value > field.max) return false
            return ((value - field.min) % field.step) === 0
        }
        if (type === "select" || type === "choice") {
            if (!field.options || !Array.isArray(field.options) || field.options.length === 0) return false
            for (var i = 0; i < field.options.length; i++) {
                if (typeof field.options[i] !== "string" || field.options[i] === "") return false
                for (var j = 0; j < i; j++) if (field.options[j] === field.options[i]) return false
            }
            return typeof value === "string" && field.options.indexOf(value) >= 0
        }
        return false
    }

    function fieldMap() {
        var fields = schemaFields()
        var map = {}
        for (var i = 0; i < fields.length; i++) map[fields[i].key] = fields[i]
        return map
    }

    function invalidCurrentKeys() {
        var out = []
        if (!pkg) return out
        var map = fieldMap()
        var current = pkg.settings_values
        if (!current || typeof current !== "object" || Array.isArray(current)) return out
        for (var key in current) {
            if (!Object.prototype.hasOwnProperty.call(current, key)) continue
            if (!Object.prototype.hasOwnProperty.call(map, key)) out.push({ key: key, reason: "removed" })
            else if (!settingValueValid(map[key], current[key])) out.push({ key: key, reason: "incompatible" })
        }
        return out
    }

    function resetMessage() {
        var removed = []
        var incompatible = []
        var list = resetKeys || []
        for (var i = 0; i < list.length; i++) {
            if (!list[i]) continue
            if (list[i].reason === "removed") removed.push(String(list[i].key))
            else incompatible.push(String(list[i].key))
        }
        var parts = []
        if (removed.length) parts.push("Removed: " + removed.join(", "))
        if (incompatible.length) parts.push("Incompatible: " + incompatible.join(", "))
        return parts.length ? "Settings reset required — " + parts.join("; ") : ""
    }

    function sliderMin(field) {
        return (field && isInteger(field.min)) ? field.min : 0
    }

    function sliderMax(field) {
        return (field && isInteger(field.max)) ? field.max : 100
    }

    function sliderStep(field) {
        return (field && isInteger(field.step) && field.step > 0) ? field.step : 1
    }

    onPkgChanged: {
        if (!pkg || pkg.id !== loadedPkgId) {
            loadedPkgId = pkg ? pkg.id : ""
            dirty = false
            feedback = ""
            draftRevision = 0
            resetApproved = false
        } else if (dirty) return
        var invalid = invalidCurrentKeys()
        resetKeys = invalid
        if (invalid.length > 0) {
            dirty = true
            resetApproved = false
        } else {
            resetApproved = true
        }
        var init = {}
        if (pkg && pkg.settings_schema) {
            var current = pkg.settings_values || {}
            var fields = schemaFields()
            for (var i = 0; i < fields.length; i++) {
                var item = fields[i]
                var hasValue = current && Object.prototype.hasOwnProperty.call(current, item.key)
                init[item.key] = (hasValue && settingValueValid(item, current[item.key])) ? current[item.key] : item.default
            }
        }
        draftValues = init
    }

    function setValue(key, val) {
        if (typeof key !== "string" || key.replace(/^\s+|\s+$/g, "") === "") return
        var map = fieldMap()
        if (!Object.prototype.hasOwnProperty.call(map, key)) return
        if (!settingValueValid(map[key], val)) return
        var copy = {}
        for (var k in draftValues) copy[k] = draftValues[k]
        copy[key] = val
        draftValues = copy
        draftRevision++
        dirty = true
        feedback = ""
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
            onClicked: view.backRequested()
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
            text: view.pkg ? (view.pkg.name || view.pkg.id) : ""
        }
        LabelButton {
            id: noteLabel
            anchors.right: parent.right
            width: 260 * u; height: parent.height
            text: !view.daemonOnline ? "Offline" : view.busy ? "Saving..." : view.resetPending && !view.resetApproved ? "Approve Reset" : "Apply"
            enabled: view.dirty && !view.busy && view.daemonOnline && (!view.resetPending || view.resetApproved)
            onClicked: view.saveRequested(view.pkg.id, view.draftValues, view.draftRevision)
        }
        Rectangle {
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: Theme.ambiance(Style, "global_header_bottom_line_height", 2)
            color: Theme.ambiance(Style, "global_header_bottom_line_color", "#2EA8E6")
        }
    }
    NacText {
        id: message
        anchors.top: header.bottom
        width: parent.width; height: text ? 52 * u : 0
        text: view.feedback
        color: Theme.ambiance(Style, "color_orange", "#F59E0B")
    }
    Item {
        id: resetBar
        anchors { top: message.bottom; left: parent.left; right: parent.right }
        height: visible ? 72 * u : 0
        visible: view.resetPending
        NacText {
            anchors { left: parent.left; leftMargin: 24 * u; right: resetButton.left; rightMargin: 12 * u; verticalCenter: parent.verticalCenter }
            size: 24 * u
            color: Theme.ambiance(Style, "color_orange", "#F59E0B")
            wrapMode: Text.Wrap
            maximumLineCount: 2
            text: view.resetNotice
        }
        LabelButton {
            id: resetButton
            anchors.right: parent.right
            width: 240 * u; height: parent.height
            text: view.resetApproved ? "Reset Approved ✓" : "Approve Reset"
            enabled: !view.resetApproved && !view.busy
            onClicked: { view.resetApproved = true; view.dirty = true }
        }
    }
    Quick.ListView {
        id: schemaList
        anchors { top: resetBar.bottom; bottom: parent.bottom; left: parent.left; right: parent.right; leftMargin: 24 * u; rightMargin: bar.needed ? bar.width : 24 * u }
        clip: true
        boundsBehavior: Quick.Flickable.StopAtBounds
        model: view.schemaFields()
        delegate: Item {
            id: rowItem
            width: schemaList.width; height: 108 * u
            property var field: modelData && typeof modelData === "object" && !Array.isArray(modelData) ? modelData : ({})
            property string fType: view.fieldType(field)
            property var currentVal: view.draftValues[field.key]
            property var options: (field.options && field.options.length !== undefined) ? field.options : []
            property var labels: {
                var out = []
                for (var i = 0; i < options.length; i++) {
                    var item = options[i]
                    if (item === null || item === undefined) { out.push(""); continue }
                    out.push(String(item.label !== undefined ? item.label : item))
                }
                return out
            }
            function optionValue(i) {
                var item = options[i]
                if (item === null || item === undefined) return ""
                return item.value !== undefined ? item.value : item
            }
            Column {
                anchors { left: parent.left; right: controlHost.left; verticalCenter: parent.verticalCenter }
                NacText { width: parent.width; size: 34 * u; text: rowItem.field.label || rowItem.field.key }
                NacText { width: parent.width; size: 24 * u; color: Theme.ambiance(Style, "color_info", "#A8B5C2"); text: rowItem.field.description || "" }
            }
            Item {
                id: controlHost
                anchors.right: parent.right
                width: parent.width * 0.55; height: parent.height
                ToggleSwitch {
                    visible: rowItem.fType === "toggle" || rowItem.fType === "bool"
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    checkable: false
                    enabled: !view.busy
                    checked: !!rowItem.currentVal
                    onClicked: view.setValue(rowItem.field.key, !rowItem.currentVal)
                }
                Row {
                    visible: rowItem.fType === "slider" || rowItem.fType === "range"
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    NacText {
                        anchors.verticalCenter: parent.verticalCenter
                        width: controlHost.width * 0.28
                        text: (rowItem.currentVal !== undefined ? String(rowItem.currentVal) : "") + " " + (rowItem.field.unit || "")
                    }
                    Slider {
                        enabled: !view.busy
                        width: controlHost.width * 0.72
                        anchors.verticalCenter: parent.verticalCenter
                        minimum: view.sliderMin(rowItem.field)
                        maximum: view.sliderMax(rowItem.field)
                        stepSize: view.sliderStep(rowItem.field)
                        value: Math.max(minimum, Math.min(maximum, Number(rowItem.currentVal !== undefined ? rowItem.currentVal : minimum)))
                        showProgress: true
                        onValueUpdated: {
                            if (stepSize <= 0) { view.setValue(rowItem.field.key, value); return }
                            var snapped = Math.round((value - minimum) / stepSize) * stepSize + minimum
                            var isIntStep = Math.floor(stepSize) === stepSize && Math.floor(minimum) === minimum
                            view.setValue(rowItem.field.key, isIntStep ? Math.round(snapped) : Number(snapped.toFixed(2)))
                        }
                    }
                }

                Quick.Flickable {
                    visible: rowItem.fType === "select" || rowItem.fType === "choice"
                    anchors.fill: parent
                    clip: true
                    contentWidth: choices.width
                    contentHeight: height
                    boundsBehavior: Quick.Flickable.StopAtBounds
                    NacChoice {
                        id: choices
                        anchors.verticalCenter: parent.verticalCenter
                        u: view.u
                        enabled: !view.busy
                        names: rowItem.labels
                        wide: controlHost.width / Math.max(1, Math.min(4, names.length))
                        chosen: {
                            for (var i = 0; i < names.length; i++)
                                if (String(rowItem.optionValue(i)) === String(rowItem.currentVal)) return i
                            return -1
                        }
                        onPicked: view.setValue(rowItem.field.key, rowItem.optionValue(number))
                    }
                }
            }
            Rectangle { width: parent.width; height: 1; anchors.bottom: parent.bottom; color: Theme.ambiance(Style, "color_3", "#334155") }
        }
    }
    NacScroller {
        id: bar
        list: schemaList
        line: 108 * u
        anchors { top: schemaList.top; bottom: schemaList.bottom; right: parent.right }
        width: 110 * u
    }
}
