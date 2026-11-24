// SPDX-License-Identifier: GPL-3.0-or-later
// A comic: the pictures of a .cbz / .cbr / .cb7 / .cbt, or of a folder, read as a book with page turns
// (Book.qml) or as a Webtoon strip (Strip.qml). Tall pages, the shape of a Webtoon, open as a strip;
// the toolbar switches, and the choice holds for the comics after.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import com.howlpeek

Item {
    id: view
    property string path
    property bool folder // a folder of pictures: the rail offers the way back to the folder view
    signal back
    readonly property string failure: comic.error ? "This comic can't be read. " + comic.error : ""
    readonly property string status: comic.loading ? "unpacking…" : "" // for the window's info line

    Comic { id: comic }
    onPathChanged: comic.load(path)
    Component.onCompleted: if (path) comic.load(path)

    readonly property var pages: JSON.parse(comic.pages) // [[url, width, height], …]
    // Webtoon pages are much taller than wide; ordinary comic pages are not
    readonly property bool tall: {
        const ratios = pages.map(p => p[2] / p[1]).sort((a, b) => a - b)
        return ratios.length > 0 && ratios[Math.floor(ratios.length / 2)] > 2.2
    }
    property string chosen // "book" or "strip" once you pick one in the rail; until then the pages' shape decides
    readonly property string layout: chosen || (tall ? "strip" : "book")
    readonly property Item shown: layout === "book" ? book : strip

    // For the window, which fits itself to a new file: a spread, or a strip as tall as the screen allows
    readonly property size natural: pages.length === 0 ? Qt.size(0, 0)
        : layout === "book" ? Qt.size(2 * book.maxSize.width + 48, book.maxSize.height + 48)
        : Qt.size(Screen.desktopAvailableHeight * 0.75 + 16, Screen.desktopAvailableHeight) // Strip.qml's column
    readonly property Item stage: view

    function setLayout(name) {
        const page = shown.currentPage
        chosen = name
        Qt.callLater(() => view.shown.goToPage(page))
    }
    Shortcut { sequence: "B"; onActivated: view.setLayout("book") }
    Shortcut { sequence: "W"; onActivated: view.setLayout("strip") }

    /// ↑ / ↓ scroll the strip; in the book they go to the window, which moves between files
    function stepVertical(delta) {
        if (layout !== "strip")
            return false
        strip.scrollBy(delta * 0.25)
        return true
    }

    RowLayout {
        id: bar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: 4
        anchors.leftMargin: 12
        anchors.rightMargin: 52 // room for the floating side-panel button
        spacing: 2
        Label {
            Layout.fillWidth: true
            text: view.shown.label
            elide: Text.ElideRight
            enabled: false // dimmed: information, not a control
        }
        Tool { visible: view.folder; name: "folder"; label: "Folder"; tip: "Back to the folder"; onClicked: view.back() }
        Tool { name: "view-pages-facing"; label: "Book"; tip: "Two pages side by side, turned like paper (B)"; checked: view.layout === "book"; onClicked: view.setLayout("book") }
        Tool { name: "view-pages-continuous"; label: "Webtoon"; tip: "One strip with no gaps (W)"; checked: view.layout === "strip"; onClicked: view.setLayout("strip") }
        Tool { visible: view.layout === "strip"; name: "zoom-out"; tip: "Narrower (Ctrl+wheel)"; onClicked: strip.setZoom(1 / 1.15) }
        Tool { visible: view.layout === "strip"; name: "zoom-in"; tip: "Wider (Ctrl+wheel)"; onClicked: strip.setZoom(1.15) }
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

    Book {
        id: book
        anchors.fill: parent
        anchors.topMargin: bar.height + 8
        visible: view.layout === "book"
        pageCount: view.pages.length
        pageSize: page => Qt.size(view.pages[page][1], view.pages[page][2])
        pageSource: page => view.pages[page][0]
        maxDensity: 1 // a photo's pixels are all there is: never enlarge them
    }
    Strip {
        id: strip
        anchors.fill: parent
        anchors.topMargin: bar.height + 8
        visible: view.layout === "strip"
        pageCount: book.pageCount
        pageSize: book.pageSize
        pageSource: book.pageSource
        maxDensity: 1
    }

    BusyIndicator { anchors.centerIn: parent; running: comic.loading }
}
