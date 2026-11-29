// SPDX-License-Identifier: GPL-3.0-or-later
// The theme's own raised button with a Lucide icon, like HowlStore's Install.
import QtQuick
import QtQuick.Controls

Button {
    id: button
    property string name // the icon, see Lucide.qml
    property string label // not `text`: the theme draws that one itself, under this content
    property string tip
    implicitHeight: 36
    implicitWidth: Math.max(96, row.implicitWidth + 28)
    Accessible.name: label
    focusPolicy: Qt.NoFocus // clicking it must not steal Space and the arrow keys
    ToolTip.visible: hovered && tip !== ""
    ToolTip.text: tip
    ToolTip.delay: 500
    Rectangle { // open or in use: some themes draw `checked` like any other button
        anchors.fill: parent
        radius: 6
        color: Qt.alpha(button.palette.buttonText, 0.16)
        visible: button.checked
    }
    contentItem: Item {
        opacity: button.enabled ? 1 : 0.4
        Row {
            id: row
            anchors.centerIn: parent
            spacing: 6
            Lucide { name: button.name; width: 18; height: 18; color: button.palette.buttonText; anchors.verticalCenter: parent.verticalCenter }
            Label { text: button.label; color: button.palette.buttonText; anchors.verticalCenter: parent.verticalCenter }
        }
    }
}
