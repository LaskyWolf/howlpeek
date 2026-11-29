// SPDX-License-Identifier: GPL-3.0-or-later
// A rounded panel, like HowlStore's lists. What is put in it is stacked.
import QtQuick
import QtQuick.Layouts

Rectangle {
    default property alias content: body.data
    property alias spacing: body.spacing
    implicitWidth: body.implicitWidth + 28
    implicitHeight: body.implicitHeight + 28
    radius: 10
    color: palette.alternateBase
    ColumnLayout {
        id: body
        x: 14
        y: 14
        width: parent.width - 28
        spacing: 10
    }
}
