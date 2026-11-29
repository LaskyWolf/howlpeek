// SPDX-License-Identifier: GPL-3.0-or-later
// The Details section under the preview (the Details button, key I): a card with everything HowlPeek knows about
// the file, and a card with the tools that convert it.
// Main.qml sets `path` only while the section is open, so browsing with it closed reads nothing.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import com.howlpeek

ScrollView {
    id: section
    property alias path: details.path
    contentWidth: availableWidth // long values wrap instead of scrolling sideways
    ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

    signal openFile(string path) // a converted file's name was clicked: preview it here

    Details { id: details }
    Tools { id: tools; path: details.path }
    Desktop { id: desktop }

    // The details are one two-column table, so the label column lines up across its groups
    readonly property var cells: {
        if (!details.sections)
            return []
        const out = []
        for (const group of JSON.parse(details.sections)) {
            out.push({ kind: "title", text: group.t })
            for (const [label, value, link] of group.r)
                out.push({ kind: "label", text: label }, { kind: "value", text: value, link: link })
        }
        return out
    }

    component Heading: Label {
        font.pointSize: 12
        font.bold: true
    }

    RowLayout {
        width: section.availableWidth
        spacing: 12

        Card {
            Layout.fillWidth: true
            Layout.preferredWidth: 3
            Layout.alignment: Qt.AlignTop
            Heading { text: "Details" }
            Label {
                visible: !details.sections
                text: "Reading…"
                opacity: 0.75
            }
            GridLayout {
                id: table
                Layout.fillWidth: true
                columns: 2
                columnSpacing: 8
                rowSpacing: 4
                Repeater {
                    model: section.cells
                    Label {
                        required property var modelData
                        required property int index
                        Layout.columnSpan: modelData.kind === "title" ? 2 : 1
                        Layout.topMargin: modelData.kind === "title" && index > 0 ? 10 : 0
                        Layout.preferredWidth: modelData.kind === "label" ? table.width * 0.3 : -1
                        Layout.fillWidth: modelData.kind !== "label"
                        Layout.alignment: Qt.AlignTop
                        font.bold: modelData.kind === "title"
                        opacity: modelData.kind === "label" ? 0.75 : 1
                        wrapMode: Text.Wrap // breaks long paths and codec names anywhere when it must
                        textFormat: modelData.link ? Text.StyledText : Text.PlainText
                        text: modelData.link ? "<a href=\"" + modelData.link + "\">" + modelData.text + "</a>" : modelData.text
                        onLinkActivated: link => Qt.openUrlExternally(link)
                        HoverHandler { enabled: !!modelData.link; cursorShape: Qt.PointingHandCursor }
                    }
                }
            }
        }

        Card {
            Layout.fillWidth: true
            Layout.preferredWidth: 2
            Layout.alignment: Qt.AlignTop
            Heading { text: "Tools" }
            RowLayout { // the latest job: progress, then a link to what it made, or the error
                Layout.fillWidth: true
                visible: tools.status !== ""
                spacing: 4
                Label {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    textFormat: Text.StyledText
                    text: tools.status
                    onLinkActivated: section.openFile(tools.result)
                    HoverHandler { enabled: tools.result !== ""; cursorShape: Qt.PointingHandCursor }
                    ToolTip.visible: tools.result !== "" && hoveredLink !== ""
                    ToolTip.text: "Preview it here"
                }
                BusyIndicator {
                    visible: tools.busy
                    running: tools.busy
                    Layout.preferredWidth: 24
                    Layout.preferredHeight: 24
                }
                Tool { visible: tools.result !== ""; name: "folder-open"; tip: "Show in folder"; onClicked: desktop.showInFolder(tools.result) }
            }
            Repeater {
                model: tools.targets ? JSON.parse(tools.targets) : []
                Button {
                    required property var modelData
                    Layout.fillWidth: true
                    Layout.minimumHeight: 36
                    focusPolicy: Qt.NoFocus // clicking it must not steal Space and the arrow keys
                    text: modelData[1]
                    onClicked: tools.start(modelData[0])
                }
            }
            Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: tools.targets === "[]" || !tools.targets ? "No tools for this type of file."
                                                               : "Saved next to the original. Existing files are never replaced."
                opacity: 0.75
            }
        }
    }
}
