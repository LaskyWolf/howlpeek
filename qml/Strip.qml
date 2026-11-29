// SPDX-License-Identifier: GPL-3.0-or-later
// Pages as a Webtoon: one column, page under page with no gap, scrolled like a long strip.
// The owner gives the number of pages, each page's size and its picture, as for Book.qml.
// Page Up / Page Down, ↑ / ↓ and the wheel scroll; Home / End jump to the ends; Ctrl+wheel and the corner's
// buttons make the column wider or narrower.
import QtQuick
import QtQuick.Controls
import org.kde.kirigami as Kirigami

ListView {
    id: strip
    property int pageCount
    property var pageSize: page => Qt.size(1, 1)
    property var pageSource: page => ""
    property real maxDensity: Infinity
    // The column: three quarters of the window's height wide, like a phone held up, never wider than the window
    property real zoom: 1
    readonly property real column: Math.min(width - 16, Math.max(360, height * 0.75) * zoom)
    readonly property int currentPage: Math.max(0, indexAt(width / 2, contentY + height / 3))
    readonly property string label: pageCount > 0 ? `Page ${currentPage + 1} of ${pageCount}` : ""

    model: pageCount
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    cacheBuffer: Math.max(0, height * 3) // the pages ahead are decoded before they scroll in
    ScrollBar.vertical: ScrollBar {}
    MiddlePan { view: strip }
    // Wheel steps glide instead of jumping
    flickDeceleration: 4000
    maximumFlickVelocity: 6000

    function setZoom(factor) {
        const page = currentPage
        zoom = Math.min(Math.max(zoom * factor, 0.3), 3)
        Qt.callLater(goToPage, page)
    }
    function goToPage(page) { positionViewAtIndex(Math.max(0, Math.min(page, pageCount - 1)), ListView.Beginning) }

    /// Scrolls by a share of the window, gliding; the window's ↑ / ↓ come here
    function scrollBy(share) {
        glide.to = Math.max(0, Math.min(contentHeight - height, contentY + height * share))
        glide.restart()
    }
    NumberAnimation { id: glide; target: strip; property: "contentY"; duration: Kirigami.Units.longDuration; easing.type: Easing.OutCubic }

    Shortcut { sequences: [StandardKey.MoveToNextPage]; enabled: strip.visible; onActivated: strip.scrollBy(0.9) }
    Shortcut { sequences: [StandardKey.MoveToPreviousPage]; enabled: strip.visible; onActivated: strip.scrollBy(-0.9) }
    Shortcut { sequences: ["Home", StandardKey.MoveToStartOfDocument]; enabled: strip.visible; onActivated: strip.positionViewAtBeginning() }
    Shortcut { sequences: ["End", StandardKey.MoveToEndOfDocument]; enabled: strip.visible; onActivated: strip.positionViewAtEnd() }

    WheelHandler {
        acceptedModifiers: Qt.ControlModifier
        onWheel: event => strip.setZoom(event.angleDelta.y > 0 ? 1.15 : 1 / 1.15)
    }

    delegate: Item {
        id: slot
        required property int index
        readonly property size size: strip.pageSize(index)
        width: strip.width
        height: Math.round(strip.column * size.height / Math.max(1, size.width))

        Image {
            anchors.horizontalCenter: parent.horizontalCenter
            width: strip.column
            height: parent.height
            asynchronous: true
            retainWhileLoading: true // a page drawn again keeps its old picture until the new one is ready
            readonly property real wanted: Math.min(strip.column / Math.max(1, slot.size.width) * Screen.devicePixelRatio, strip.maxDensity)
            // Pixels per point, kept while the window or the Details section changes size: a page shown a bit smaller
            // uses the sharper picture it has, and only a page grown past it is drawn again, once the size settles.
            property real density
            onWantedChanged: if (!density) density = wanted; else settle.restart()
            Component.onCompleted: density = wanted
            Timer { id: settle; interval: 250; onTriggered: if (parent.wanted > parent.density * 1.1 || parent.wanted < parent.density / 2) parent.density = parent.wanted }
            sourceSize: Qt.size(Math.round(slot.size.width * density), Math.round(slot.size.height * density))
            source: density > 0 ? strip.pageSource(slot.index) : ""
            // A page still decoding shows as faint paper, so the strip never flashes the window behind
            Rectangle {
                anchors.fill: parent
                color: Qt.alpha(Kirigami.Theme.textColor, 0.06)
                opacity: parent.status === Image.Ready ? 0 : 1
                Behavior on opacity { NumberAnimation { duration: Kirigami.Units.shortDuration } }
            }
        }
    }
}
