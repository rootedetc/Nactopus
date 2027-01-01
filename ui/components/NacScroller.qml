// The car's way to show where a list stands: arrow up, line with a ring, arrow down.
import QtQuick 2.0
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Item {
    id: scroller
    property var list                             // a ListView whose lines are all equally high
    property real line: 1                         // that height
    readonly property bool needed: list && list.contentHeight > list.height + 1
    readonly property real way: Math.max(1, list ? list.contentHeight - list.height : 1)
    function go(step) {
        if (!list || line <= 0) return
        var y = Math.round(list.contentY / line + step) * line
        list.contentY = Math.max(0, Math.min(way, y))
    }
    visible: needed

    IconHighlightButton {
        id: up
        anchors { top: parent.top; horizontalCenter: parent.horizontalCenter }
        width: parent.width; height: ScreenInfo.dpiPx(80)
        enabled: scroller.needed && scroller.list.contentY > 1
        iconSource: "fond_button_scroolbar_big_up"
        onClicked: scroller.go(-3)
    }
    Item {
        id: path
        anchors { top: up.bottom; bottom: down.top; left: parent.left; right: parent.right }
        Rectangle { anchors.horizontalCenter: parent.horizontalCenter; width: Theme.ambiance(Style, "global_slider_line_height", 4); height: parent.height; color: Theme.ambiance(Style, "global_slider_line_color", "#334155") }
        Image {
            anchors.horizontalCenter: parent.horizontalCenter
            source: "image://icontactile/curseur"
            y: scroller.needed ? (parent.height - height) * Math.max(0, Math.min(1, scroller.list.contentY / scroller.way)) : 0
        }
    }
    IconHighlightButton {
        id: down
        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter }
        width: parent.width; height: ScreenInfo.dpiPx(80)
        enabled: scroller.needed && scroller.list.contentY < scroller.way - 1
        iconSource: "fond_button_scroolbar_big_down"
        onClicked: scroller.go(3)
    }
}
