// One line of text in the car's font. "size" in pixels.
import QtQuick 2.0
import UiKit 1.0
import "../NactopusTheme.js" as Theme

Label {
    property real size: ScreenInfo.dpiPx(24)
    font.pixelSize: Math.max(8, Math.round(size))
    maximumLineCount: 1
    elide: Text.ElideRight
    textFormat: Text.PlainText
    color: Theme.ambiance(Style, "color_white", "#FFFFFF")
}
