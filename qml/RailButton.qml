// SPDX-License-Identifier: GPL-3.0-or-later
// A button in the tool rail on the left of the window: an icon, with its name and key in the tooltip.
// Checked, it lights up and a short bar grows beside it, so the active mode reads at a glance.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

AbstractButton {
    id: button
    property string name // the icon
    property string tip // "Subject: click what to keep (S)"
    Layout.alignment: Qt.AlignHCenter
    implicitWidth: 40
    implicitHeight: 40
    padding: 9
    focusPolicy: Qt.NoFocus // Space and the arrow keys stay with the window
    hoverEnabled: true
    ToolTip.visible: hovered && tip !== ""
    ToolTip.text: tip
    ToolTip.delay: Kirigami.Units.toolTipDelay

    scale: pressed ? 0.9 : 1
    Behavior on scale { NumberAnimation { duration: Kirigami.Units.shortDuration; easing.type: Easing.OutCubic } }

    contentItem: Kirigami.Icon {
        source: button.name
        opacity: button.enabled ? 1 : 0.35
    }

    background: Rectangle {
        radius: 9
        color: button.checked ? Qt.alpha(Kirigami.Theme.highlightColor, 0.25)
            : button.hovered ? Qt.alpha(Kirigami.Theme.textColor, 0.1) : "transparent"
        border.color: button.checked ? Qt.alpha(Kirigami.Theme.highlightColor, 0.6) : "transparent"
        Behavior on color { ColorAnimation { duration: Kirigami.Units.shortDuration } }
        Behavior on border.color { ColorAnimation { duration: Kirigami.Units.shortDuration } }

        Rectangle { // the bar on the rail's edge
            x: -6
            anchors.verticalCenter: parent.verticalCenter
            width: 3
            height: button.checked ? 18 : 0
            radius: 1.5
            color: Kirigami.Theme.highlightColor
            Behavior on height { NumberAnimation { duration: Kirigami.Units.longDuration; easing.type: Easing.OutCubic } }
        }
    }
}
