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
    property real u: height / 631
    property var draftValues: ({})
    property string loadedPkgId: ""
    property int draftRevision: 0
    property bool dirty: false
    property bool busy: false
    property bool daemonOnline: true
    property string feedback: ""

    signal backRequested()
    signal saveRequested(string pkgId, var values, int revision)

    onPkgChanged: {
        if (!pkg || pkg.id !== loadedPkgId) {
            loadedPkgId = pkg ? pkg.id : ""
            dirty = false
            feedback = ""
            draftRevision = 0
        } else if (dirty) return
        var init = {}
        if (pkg && pkg.settings_schema) {
            var current = pkg.settings_values || {}
            for (var i = 0; i < pkg.settings_schema.length; i++) {
                var item = pkg.settings_schema[i]
                init[item.key] = current[item.key] !== undefined ? current[item.key] : item.default
            }
        }
        draftValues = init
    }

    function setValue(key, val) {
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
            width: 220 * u; height: parent.height
            text: !view.daemonOnline ? "Offline" : view.busy ? "Saving..." : "Apply"
            enabled: view.dirty && !view.busy && view.daemonOnline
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
    Quick.ListView {
        id: schemaList
        anchors { top: message.bottom; bottom: parent.bottom; left: parent.left; right: parent.right; leftMargin: 24 * u; rightMargin: bar.needed ? bar.width : 24 * u }
        clip: true
        boundsBehavior: Quick.Flickable.StopAtBounds
        model: view.pkg ? view.pkg.settings_schema || [] : []
        delegate: Item {
            id: rowItem
            width: schemaList.width; height: 108 * u
            property var field: modelData
            property string fType: (field.type || "toggle").toLowerCase()
            property var currentVal: view.draftValues[field.key]
            property var options: field.options || []
            property var labels: {
                var out = []
                for (var i = 0; i < options.length; i++) out.push(String(options[i].label !== undefined ? options[i].label : options[i]))
                return out
            }
            function optionValue(i) {
                return options[i].value !== undefined ? options[i].value : options[i]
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
                        text: String(rowItem.currentVal) + " " + (rowItem.field.unit || "")
                    }
                    Slider {
                        enabled: !view.busy
                        width: controlHost.width * 0.72
                        anchors.verticalCenter: parent.verticalCenter
                        minimum: rowItem.field.min !== undefined ? rowItem.field.min : 0
                        maximum: rowItem.field.max !== undefined ? rowItem.field.max : 100
                        stepSize: rowItem.field.step !== undefined ? rowItem.field.step : 1
                        value: Number(rowItem.currentVal !== undefined ? rowItem.currentVal : minimum)
                        showProgress: true
                        onValueUpdated: {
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
