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

    // Native NAC background
    Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_content_background_color", Theme.colors.bgBase) }
    Image { anchors.fill: parent; source: Theme.ambiance(Style, "secondaryScreenBackgroundImageSource", "") }
    MouseArea { anchors.fill: parent }

    // Header matching NAC Page.qml
    Item {
        id: header
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: Theme.ambiance(Style, "fcb_header_height", Theme.px(88, view.u))

        BackButton {
            id: backBtn
            width: ScreenInfo.dpiPx(80)
            height: parent.height
            onClicked: view.backRequested()
            VerticalSeparator { anchors.right: parent.right; visible: !backBtn.pressed }
        }

        Label {
            anchors { left: backBtn.right; leftMargin: Theme.px(20, view.u); right: saveBtn.left; rightMargin: Theme.px(16, view.u); verticalCenter: parent.verticalCenter }
            text: view.pkg ? ((view.pkg.name || view.pkg.id) + " \u2014 Settings") : "Settings"
            color: Theme.ambiance(Style, "global_header_font_color", Theme.colors.textPrimary)
            font.pixelSize: Theme.ambiance(Style, "global_header_font_size", Theme.px(Theme.typography.h2, view.u))
            font.weight: Font.Light
            elide: Text.ElideRight
            maximumLineCount: 1
        }

        // Save button
        Rectangle {
            id: saveBtn
            anchors { right: parent.right; rightMargin: Theme.px(24, view.u); verticalCenter: parent.verticalCenter }
            width: Theme.px(150, view.u)
            height: Theme.px(56, view.u)
            radius: Theme.px(Theme.spacing.buttonRadius, view.u)
            color: !view.dirty || view.busy
                   ? Theme.colors.bgSurfaceElevated
                   : (saveMouse.pressed ? Theme.colors.accentPressed : Theme.colors.accent)
            border.width: 1
            border.color: view.dirty ? Theme.colors.accent : Theme.colors.borderSubtle

            Label {
                anchors.centerIn: parent
                text: !view.daemonOnline ? "Offline" : (view.busy ? "Saving..." : "Apply")
                color: view.dirty && !view.busy ? Theme.colors.bgBase : Theme.colors.textMuted
                font.pixelSize: Theme.px(Theme.typography.body, view.u)
                font.weight: Font.Bold
            }
            MouseArea {
                id: saveMouse
                anchors.fill: parent
                enabled: view.dirty && !view.busy
                onClicked: view.saveRequested(view.pkg.id, view.draftValues, view.draftRevision)
            }
        }

        Rectangle {
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: Theme.ambiance(Style, "global_header_bottom_line_height", 2)
            color: Theme.ambiance(Style, "global_header_bottom_line_color", Theme.colors.borderSubtle)
        }
    }

    // Dynamic schema list
    Quick.ListView {
        id: schemaList
        anchors {
            top: header.bottom
            topMargin: Theme.px(10, view.u)
            left: parent.left
            leftMargin: Theme.px(28, view.u)
            right: parent.right
            rightMargin: Theme.px(28, view.u)
            bottom: statusFooter.top
        }
        clip: true
        boundsBehavior: Quick.Flickable.StopAtBounds
        model: (view.pkg && view.pkg.settings_schema) ? view.pkg.settings_schema : []

        delegate: Item {
            id: rowItem
            width: schemaList.width
            height: Theme.px(Theme.spacing.rowHeight, view.u)

            readonly property var field: modelData
            readonly property string fType: (field.type || "toggle").toLowerCase()
            readonly property var currentVal: view.draftValues[field.key]

            // Label & description on the left
            Column {
                anchors { left: parent.left; right: controlHost.left; rightMargin: Theme.px(20, view.u); verticalCenter: parent.verticalCenter }
                spacing: Theme.px(4, view.u)

                Label {
                    width: parent.width
                    text: rowItem.field.label || rowItem.field.key
                    color: Theme.colors.textPrimary
                    font.pixelSize: Theme.px(Theme.typography.h3, view.u)
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }

                Label {
                    visible: !!rowItem.field.description
                    width: parent.width
                    text: rowItem.field.description || ""
                    color: Theme.colors.textSecondary
                    font.pixelSize: Theme.px(Theme.typography.caption, view.u)
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }
            }

            // Right-aligned dynamic control
            Item {
                id: controlHost
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                width: rowItem.fType === "slider" || rowItem.fType === "range"
                       ? Theme.px(480, view.u)
                       : (rowItem.fType === "select" || rowItem.fType === "choice" ? Theme.px(420, view.u) : Theme.px(140, view.u))
                height: parent.height

                // 1) TOGGLE / BOOL
                ToggleSwitch {
                    visible: rowItem.fType === "toggle" || rowItem.fType === "bool"
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    checkable: false
                    enabled: !view.busy
                    checked: !!rowItem.currentVal
                    onClicked: view.setValue(rowItem.field.key, !rowItem.currentVal)
                }

                // 2) SLIDER / RANGE
                Row {
                    visible: rowItem.fType === "slider" || rowItem.fType === "range"
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    spacing: Theme.px(14, view.u)

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Theme.px(100, view.u)
                        horizontalAlignment: Text.AlignRight
                        text: (rowItem.currentVal !== undefined ? rowItem.currentVal : (rowItem.field.min || 0))
                              + (rowItem.field.unit ? " " + rowItem.field.unit : "")
                        color: Theme.colors.accent
                        font.pixelSize: Theme.px(Theme.typography.h3, view.u)
                        font.weight: Font.DemiBold
                    }

                    Slider {
                        enabled: !view.busy
                        width: Theme.px(350, view.u)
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

                // 3) SELECT / CHOICE (native NAC segmented bar)
                Quick.Flickable {
                    visible: rowItem.fType === "select" || rowItem.fType === "choice"
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                    height: Theme.px(68, view.u)
                    contentWidth: optRow.implicitWidth
                    contentHeight: height
                    clip: true
                    flickableDirection: Quick.Flickable.HorizontalFlick
                    Row {
                        id: optRow
                        spacing: Theme.px(4, view.u)

                        Repeater {
                            model: (rowItem.field.options && rowItem.field.options.length) ? rowItem.field.options : []
                            Item {
                                property bool selected: String(rowItem.currentVal) === String(modelData.value !== undefined ? modelData.value : modelData)
                                property string optLabel: modelData.label !== undefined ? modelData.label : String(modelData)
                                property var optValue: modelData.value !== undefined ? modelData.value : modelData

                                width: Math.max(Theme.px(100, view.u), optLbl.implicitWidth + Theme.px(28, view.u))
                                height: Theme.px(68, view.u)

                                Rectangle {
                                    anchors.fill: parent
                                    radius: Theme.px(6, view.u)
                                    color: optTouch.pressed ? Theme.colors.bgSurfacePressed : (selected ? Theme.colors.accentSoft : Theme.colors.bgSurface)
                                }
                                Label {
                                    id: optLbl
                                    anchors { horizontalCenter: parent.horizontalCenter; verticalCenter: parent.verticalCenter; verticalCenterOffset: -Theme.px(4, view.u) }
                                    text: optLabel
                                    color: selected ? Theme.colors.textPrimary : Theme.colors.textSecondary
                                    font.pixelSize: Theme.px(Theme.typography.caption, view.u)
                                    font.weight: selected ? Font.Bold : Font.Normal
                                }
                                Rectangle {
                                    anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                                    height: selected ? Theme.px(6, view.u) : Theme.px(2, view.u)
                                    color: selected ? Theme.colors.accent : Theme.colors.borderSubtle
                                }
                                MouseArea {
                                    id: optTouch
                                    anchors.fill: parent
                                    enabled: !view.busy
                                    onClicked: view.setValue(rowItem.field.key, optValue)
                                }
                            }
                        }
                    }
                }
            }

            // Bottom hairline
            Rectangle {
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                height: Math.max(1, ScreenInfo.dpiPx(1))
                color: Theme.ambiance(Style, "color_3", Theme.colors.divider)
            }
        }
    }

    // Footer status bar
    Item {
        id: statusFooter
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: Theme.px(52, view.u)

        Label {
            anchors { left: parent.left; leftMargin: Theme.px(28, view.u); verticalCenter: parent.verticalCenter }
            text: view.feedback !== "" ? view.feedback : (view.dirty ? "Unsaved changes \u2014 tap Apply to save." : "All settings synced.")
            color: view.feedback !== "" ? Theme.colors.accent : Theme.colors.textSecondary
            font.pixelSize: Theme.px(Theme.typography.caption, view.u)
        }
    }
}
