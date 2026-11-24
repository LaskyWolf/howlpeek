// SPDX-License-Identifier: GPL-3.0-or-later
// A PDF for reading: every page in one scrolling column, zoom, PageUp/PageDown, Ctrl+F search, drag to select text.
// B or the Book button shows two pages side by side instead (PdfBook.qml).
// E or the Edit button swaps the reader for the drawing editor (PdfEditor.qml).
import QtCore
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Pdf

ColumnLayout {
    id: view
    property alias source: doc.source
    property string fit: "width" // "width", "page", or "" once you zoom by hand
    readonly property var found: reader.searchModel
    property bool editing
    readonly property bool bookOn: settings.book && !editing
    // The page in view, whichever of the reader and the book shows it
    readonly property int currentPage: bookOn ? book.currentPage : reader.currentPage
    // For the window, which fits itself to a new file: one page, or a spread in the book, at 100% plus the margins
    readonly property size natural: doc.status !== PdfDocument.Ready ? Qt.size(0, 0)
        : bookOn ? Qt.size(2 * doc.maxPageWidth * 96 / 72 + 48, doc.maxPageHeight * 96 / 72 + 48)
        : Qt.size(doc.maxPageWidth * 96 / 72 + 24, doc.maxPageHeight * 96 / 72 + 24)
    readonly property Item stage: stage
    readonly property string failure: doc.status === PdfDocument.Error ? "The PDF is damaged or can't be read." : ""
    spacing: 0

    /// Swaps the reader for the drawing editor. False while it asks about unsaved drawings; `then` runs once
    /// you chose Save or Discard.
    function setEditing(on, then) {
        if (on === editing)
            return true
        if (!on) {
            if (!editor.item.leave(() => { if (view.setEditing(false)) then?.() }))
                return false
        }
        const page = editor.item?.page
        editing = on
        if (!on) {
            reader.revision++ // a save changed the file: show the drawings in it
            book.revision++
            Qt.callLater(view.bookOn ? book.goToPage : reader.goToPage, page) // once the reader is laid out again
            view.forceActiveFocus() // hand the keys back to the window
        }
        return true
    }
    Shortcut { sequence: "E"; enabled: !view.editing; onActivated: view.setEditing(true) }
    Shortcut { sequence: "B"; enabled: !view.editing; onActivated: view.setBook(!settings.book) }

    // Remembered: a reader who likes books opens every PDF as one
    Settings {
        id: settings
        location: StandardPaths.writableLocation(StandardPaths.ConfigLocation) + "/quickpeek/quickpeek.conf"
        category: "pdf"
        property bool book: false
    }

    /// Turns the book on or off on the page you were reading
    function setBook(on) {
        const page = view.currentPage
        settings.book = on
        Qt.callLater(on ? book.goToPage : reader.goToPage, page) // once the other one is laid out
    }

    PdfDocument { id: doc; onStatusChanged: view.refit() }

    function refit() {
        if (doc.status !== PdfDocument.Ready || reader.width <= 0)
            return
        const margin = 24 // the scrollbar and a little air around the page
        // the widest page fits, so a landscape page among portrait ones never needs a sideways scrollbar
        if (fit === "width")
            reader.renderScale = (reader.width - margin) / doc.maxPageWidth
        else if (fit === "page")
            reader.renderScale = Math.min((reader.width - margin) / doc.maxPageWidth, (reader.height - margin) / doc.maxPageHeight)
    }
    onFitChanged: refit()

    function zoom(factor) {
        fit = ""
        reader.renderScale = Math.min(Math.max(reader.renderScale * factor, 0.1), 10)
    }

    function goTo(page) {
        if (page >= 0 && page < doc.pageCount)
            reader.goToPage(page)
    }

    function step(delta) {
        if (found.count === 0)
            return
        const current = found.currentResult < 0 ? (delta > 0 ? -1 : 0) : found.currentResult
        found.currentResult = (current + delta + found.count) % found.count
    }

    function copy() {
        clipboard.text = reader.selectedText
        clipboard.selectAll()
        clipboard.copy()
    }
    TextEdit { id: clipboard; visible: false } // QML's way to the clipboard

    // In the book the same keys turn its pages (PdfBook.qml): two shortcuts on one key would both stay silent
    Shortcut { sequences: [StandardKey.MoveToPreviousPage]; enabled: !view.bookOn; onActivated: view.goTo(reader.currentPage - 1) }
    Shortcut { sequences: [StandardKey.MoveToNextPage]; enabled: !view.bookOn; onActivated: view.goTo(reader.currentPage + 1) }
    Shortcut { sequences: [StandardKey.ZoomIn, "Ctrl+="]; onActivated: view.zoom(1.25) }
    Shortcut { sequences: [StandardKey.ZoomOut]; onActivated: view.zoom(1 / 1.25) }
    Shortcut { sequences: [StandardKey.Find]; onActivated: searchBar.open() }
    Shortcut { sequences: [StandardKey.SelectAll]; onActivated: reader.selectAll() } // the page in view

    /// Ctrl+C: copies the selected text. False when nothing is selected, so the window copies the file.
    function copySelection() {
        if (reader.selectedText === "")
            return false
        view.copy()
        return true
    }

    RowLayout {
        Layout.fillWidth: true
        Layout.rightMargin: 52 // room for the floating side-panel button
        Layout.margins: 4
        Layout.leftMargin: 12
        spacing: 2
        visible: !view.editing

        Label {
            text: view.bookOn ? book.label : doc.pageCount > 0 ? `Page ${reader.currentPage + 1} of ${doc.pageCount}` : ""
            enabled: false // dimmed: information, not a control
        }
        Item { Layout.fillWidth: true }
        Tool { name: "edit-copy"; tip: "Copy the selected text (Ctrl+C)"; label: "Copy"; visible: reader.selectedText !== ""; onClicked: view.copy() }
        Tool { name: "edit-find"; tip: "Find (Ctrl+F)"; onClicked: searchBar.open() }
        Tool { name: "document-edit"; label: "Edit"; tip: "Draw shapes, highlight and write text on the pages (E)"; onClicked: view.setEditing(true) }
        Tool { name: "view-pages-facing"; label: "Book"; tip: "Two pages side by side, like a book (B)"; checked: settings.book; onClicked: view.setBook(!settings.book) }
        // The book always fits a whole spread to the window
        Tool { name: "zoom-out"; tip: "Zoom out (Ctrl+-)"; visible: !view.bookOn; onClicked: view.zoom(1 / 1.25) }
        Tool { name: "zoom-in"; tip: "Zoom in (Ctrl++)"; visible: !view.bookOn; onClicked: view.zoom(1.25) }
        Tool { name: "zoom-fit-width"; tip: "Fit width"; visible: !view.bookOn; checked: view.fit === "width"; onClicked: view.fit = "width" }
        Tool { name: "zoom-fit-best"; tip: "Fit page"; visible: !view.bookOn; checked: view.fit === "page"; onClicked: view.fit = "page" }
    }

    Loader {
        id: editor
        Layout.fillWidth: true
        Layout.fillHeight: true
        active: view.editing
        visible: active
        focus: true
        sourceComponent: PdfEditor {
            document: doc
            path: decodeURIComponent(doc.source.toString().replace(/^file:\/\//, ""))
            startPage: view.currentPage
            onDone: view.setEditing(false)
        }
    }

    Item {
        id: stage
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true
        visible: !view.editing

        // The pages' text selections ask for keyboard focus. Inside a scope that never gets it, they can't take
        // Space and the arrows from the window.
        FocusScope {
            anchors.fill: parent
            visible: !view.bookOn
            PdfReader {
                id: reader
                anchors.fill: parent
                document: doc
                onWidthChanged: view.refit()
                onHeightChanged: view.refit()
            }
        }

        PdfBook {
            id: book
            anchors.fill: parent
            visible: view.bookOn
            document: doc
        }

        // Ctrl+wheel zooms; without Ctrl the wheel falls through to the pages and scrolls
        Item {
            anchors.fill: parent
            enabled: !view.bookOn
            WheelHandler {
                target: null
                acceptedModifiers: Qt.ControlModifier
                onWheel: event => view.zoom(event.angleDelta.y > 0 ? 1.25 : 1 / 1.25)
            }
        }

        // Find box over the top-right corner. Typing searches, Enter / Shift+Enter jump to the next / previous match.
        Pane {
            id: searchBar
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: 12
            anchors.rightMargin: 24 // clear of the scrollbar
            visible: false
            padding: 4

            function open() {
                if (view.bookOn)
                    view.setBook(false) // matches are highlighted in the reader
                visible = true
                field.forceActiveFocus()
                field.selectAll()
            }

            function close() {
                field.clear() // clears the highlights too
                visible = false
                view.forceActiveFocus() // hand the keys back without keeping a text field focused
            }

            RowLayout {
                spacing: 2
                TextField {
                    id: field
                    implicitWidth: 220
                    placeholderText: "Find"
                    onTextChanged: reader.searchString = text
                    // Escape closes the box, not the window
                    Keys.onShortcutOverride: event => event.accepted = event.key === Qt.Key_Escape
                    Keys.onEscapePressed: searchBar.close()
                    Keys.onReturnPressed: event => view.step(event.modifiers & Qt.ShiftModifier ? -1 : 1)
                    Keys.onEnterPressed: event => view.step(event.modifiers & Qt.ShiftModifier ? -1 : 1)
                }
                Label {
                    Layout.minimumWidth: 70
                    horizontalAlignment: Text.AlignRight
                    text: !field.text ? "" : view.found.currentResult >= 0 && view.found.count > 0
                        ? `${view.found.currentResult + 1} of ${view.found.count}` : `${view.found.count} matches`
                }
                Tool { name: "go-up"; tip: "Previous match (Shift+Enter)"; onClicked: view.step(-1) }
                Tool { name: "go-down"; tip: "Next match (Enter)"; onClicked: view.step(1) }
                Tool { name: "window-close"; tip: "Close (Esc)"; onClicked: searchBar.close() }
            }
        }
    }

    component Tool: ToolButton {
        property string name
        property string tip
        property string label
        icon.name: name
        text: label
        display: label ? AbstractButton.TextBesideIcon : AbstractButton.IconOnly
        focusPolicy: Qt.NoFocus
        ToolTip.visible: hovered
        ToolTip.text: tip
    }
}
