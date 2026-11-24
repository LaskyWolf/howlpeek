// SPDX-License-Identifier: GPL-3.0-or-later
// A short line between groups of buttons in the tool rail
import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

Rectangle {
    Layout.alignment: Qt.AlignHCenter
    Layout.topMargin: 4
    Layout.bottomMargin: 4
    implicitWidth: 22
    implicitHeight: 1
    color: Qt.alpha(Kirigami.Theme.textColor, 0.2)
}
