// SPDX-License-Identifier: GPL-3.0-or-later
// A flat button in a toolbar or a card: a Lucide icon and a name, with HowlStore's shape and colors.
import QtQuick
import QtQuick.Controls

AbstractButton {
    id: button
    property string name // the icon, see Lucide.qml
    property string label
    property string tip
    property bool roomy: true // false hides the label
    property bool on // lit. Not `checked`: that one also flips by itself on every click
    readonly property bool labeled: roomy && label !== ""

    implicitWidth: labeled ? 9 + 22 + 8 + caption.implicitWidth + 10 : 40
    implicitHeight: 40
    opacity: enabled ? 1 : 0.4
    hoverEnabled: true
    focusPolicy: Qt.NoFocus // Space and the arrow keys stay on the window
    Accessible.name: label || tip
    Accessible.checkable: on
    Accessible.checked: on
    ToolTip.visible: hovered && tip !== ""
    ToolTip.text: tip
    ToolTip.delay: 500

    background: Rectangle {
        radius: 8
        // of the text color, so it shows on the window and on a card, in light and dark themes
        color: Qt.alpha(button.palette.windowText, button.on || button.down ? 0.16 : button.hovered ? 0.08 : 0)
    }
    contentItem: Item {
        Lucide {
            x: button.labeled ? 9 : (button.width - width) / 2
            anchors.verticalCenter: parent.verticalCenter
            name: button.name
        }
        Label {
            id: caption
            x: 39
            width: parent.width - x - 4
            anchors.verticalCenter: parent.verticalCenter
            visible: button.labeled
            text: button.label
            elide: Text.ElideRight
        }
    }
}
