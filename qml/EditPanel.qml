// SPDX-License-Identifier: GPL-3.0-or-later
// The side panel while a picture or a PDF is edited (ImageEditor.qml, PdfEditor.qml): a title, the tools in
// sections that scroll, and the actions that end the edit (undo, save, Done) kept at the bottom.
// An editor gives it as its `panelTools`; SidePanel.qml shows it in place of the file's details.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

ColumnLayout {
    id: panel
    property string title
    property string subtitle
    default property alias content: body.data
    property alias footer: foot.data
    spacing: 0

    Label {
        Layout.fillWidth: true
        text: panel.title
        font.bold: true
        font.pointSize: Kirigami.Theme.defaultFont.pointSize * 1.15
        elide: Text.ElideRight
    }
    Label {
        Layout.fillWidth: true
        Layout.bottomMargin: 6
        text: panel.subtitle
        elide: Text.ElideRight
        enabled: false // dimmed: information, not a control
    }

    ScrollView {
        id: scroll
        Layout.fillWidth: true
        Layout.fillHeight: true
        contentWidth: availableWidth
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        ColumnLayout {
            id: body
            width: scroll.availableWidth
            // At least as tall as the panel: sections that fill height (the tool grids) grow into the room left
            height: Math.max(implicitHeight, scroll.availableHeight)
            spacing: 4
        }
    }

    Kirigami.Separator { Layout.fillWidth: true; Layout.topMargin: 8 }
    ColumnLayout {
        id: foot
        Layout.fillWidth: true
        Layout.topMargin: 8
        spacing: 6
    }

    /// A section's name: more room above it than below, like the details' sections
    component Heading: Label {
        Layout.fillWidth: true
        Layout.topMargin: 12
        Layout.bottomMargin: 2
        font.bold: true
    }

    /// A tool: icon and name, lit while it is the one in use. With room to spare it grows taller, its icon
    /// bigger and its name under it; a tile with `brief` shows its name only then.
    component Tile: ToolButton {
        property string name
        property string tip
        property bool brief
        readonly property bool roomy: height >= 60
        implicitHeight: Kirigami.Units.gridUnit * 2 // fixed: only the room the layout gives decides `roomy`, never the content
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.maximumHeight: 84
        icon.name: name
        icon.width: roomy ? 24 : Kirigami.Units.iconSizes.smallMedium
        icon.height: roomy ? 24 : Kirigami.Units.iconSizes.smallMedium // not `icon.width`: one write to the `icon` group re-reads the other
        display: !text ? AbstractButton.IconOnly : roomy ? AbstractButton.TextUnderIcon
            : brief ? AbstractButton.IconOnly : AbstractButton.TextBesideIcon
        focusPolicy: Qt.NoFocus // the editor keeps the keys
        ToolTip.visible: hovered && tip !== ""
        ToolTip.text: tip
        ToolTip.delay: Kirigami.Units.toolTipDelay
        Rectangle { // the tool in use: the theme only draws that for buttons that toggle themselves
            anchors.fill: parent
            radius: Kirigami.Units.cornerRadius
            color: Qt.alpha(Kirigami.Theme.highlightColor, 0.2)
            border.color: Kirigami.Theme.highlightColor
            opacity: parent.checked ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: Kirigami.Units.shortDuration } }
        }
    }

    /// A color to draw with
    component Swatch: ToolButton {
        required property string modelData
        property bool current
        checked: current
        focusPolicy: Qt.NoFocus
        contentItem: Item {
            implicitWidth: 20
            implicitHeight: 20
            Rectangle {
                anchors.centerIn: parent
                width: 18
                height: 18
                radius: 9
                color: modelData
                border.color: Qt.alpha("gray", 0.67) // the dark swatch stays visible on dark themes
            }
            Rectangle { // a ring around the color in use
                anchors.centerIn: parent
                width: 24
                height: 24
                radius: 12
                color: "transparent"
                border.width: 2
                border.color: Kirigami.Theme.highlightColor
                visible: current
            }
        }
    }
}
