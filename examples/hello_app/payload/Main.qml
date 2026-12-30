import QtQuick 2.0
import UiKit 1.0

Item {
    id: root
    anchors.fill: parent
    signal closeRequested()
    property var settings: ({})

    Text {
        anchors.centerIn: parent
        text: "Hello from a synthetic QML app"
        color: "#ffffff"
        font.pixelSize: 28
    }
}
