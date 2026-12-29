// Two or three words of which one is chosen, in the look of the car's own OFF/ON switch.
import QtQuick 2.0
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Row {
    id: choice
    property var names: []
    property int chosen: -1
    property real u: 1
    property real wide: 120 * u
    signal picked(int number)
    height: 84 * u
    Repeater {
        model: choice.names.length
        Item {
            width: choice.wide; height: choice.height
            Rectangle { anchors.fill: parent; color: Theme.ambiance(Style, "global_button_background_color_down", "#1E3A5F"); visible: touch.pressed }
            NacText {
                anchors { horizontalCenter: parent.horizontalCenter; bottom: line.top; bottomMargin: 6 * u }
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                size: Math.min(30 * u, parent.height * 0.45)
                color: choice.chosen === index ? Theme.ambiance(Style, "color_white", "#FFFFFF") : Theme.ambiance(Style, "color_info", "#A8B5C2")
                text: choice.names[index]
            }
            Rectangle { id: line; y: parent.height - 16 * u; width: parent.width; height: Math.max(1, 3 * u); color: Theme.ambiance(Style, "global_toggle_color_up", "#475569") }
            Rectangle { y: line.y; width: parent.width; height: 11 * u; color: line.color; visible: choice.chosen === index }
            MouseArea { id: touch; anchors.fill: parent; onClicked: if (choice.chosen !== index) choice.picked(index) }
        }
    }
}
