// SPDX-License-Identifier: GPL-3.0-or-later
// A color to draw with, in the editors' tool cards.
import QtQuick
import QtQuick.Controls

AbstractButton {
    id: swatch
    required property string modelData
    property bool current
    implicitWidth: 32
    implicitHeight: 40
    focusPolicy: Qt.NoFocus
    Accessible.name: "Color " + modelData
    contentItem: Item {
        Rectangle {
            anchors.centerIn: parent
            width: 18
            height: 18
            radius: 9
            color: swatch.modelData
            border.color: Qt.alpha("gray", 0.67) // the dark color stays visible on dark themes
        }
        Rectangle { // a ring around the color in use
            anchors.centerIn: parent
            width: 26
            height: 26
            radius: 13
            color: "transparent"
            border.width: 2
            border.color: swatch.palette.highlight
            visible: swatch.current
        }
    }
}
