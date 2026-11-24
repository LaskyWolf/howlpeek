// SPDX-License-Identifier: GPL-3.0-or-later
// Pages as a book: two side by side, the first alone on the right like a cover. PDFs and comics both use it:
// the owner gives the number of pages, each page's size and its picture.
// One spread fills the window. The wheel, a sideways swipe, Page Up / Page Down or a click on a page turns it:
// the page swings over the spine and shows its back, like paper.
import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import org.kde.kirigami as Kirigami

Item {
    id: book
    property int pageCount
    property var pageSize: page => Qt.size(1, 1) // in any unit, the same for every page: points, pixels
    property var pageSource: page => "" // the page's picture; Image's sourceSize asks for the size it is shown at
    property real maxDensity: Infinity // picture pixels per pageSize unit: 1 for photos, which never enlarge
    // The largest width and height among the pages: one page slot fits both
    readonly property size maxSize: {
        let w = 0, h = 0
        for (let i = 0; i < pageCount; i++) {
            const size = pageSize(i)
            w = Math.max(w, size.width)
            h = Math.max(h, size.height)
        }
        return Qt.size(Math.max(w, 1), Math.max(h, 1))
    }
    // Spread 0 is the cover alone; spread n holds pages 2n-1 and 2n
    readonly property int spreadCount: pageCount > 0 ? Math.floor(pageCount / 2) + 1 : 0
    property int spread: 0
    readonly property var pages: pagesOf(spread)
    readonly property int currentPage: pages[0] >= 0 ? pages[0] : pages[1] // the first page shown
    readonly property string label: pageCount === 0 ? ""
        : pages[0] >= 0 && pages[1] >= 0 ? `Pages ${pages[0] + 1}–${pages[1] + 1} of ${pageCount}`
        : `Page ${currentPage + 1} of ${pageCount}`

    /// [left, right] page indexes of a spread, -1 where that side is empty
    function pagesOf(s) {
        const left = s === 0 ? -1 : 2 * s - 1
        const right = 2 * s < pageCount ? 2 * s : -1
        return [left, right]
    }
    function spreadOf(page) { return Math.floor((page + 1) / 2) }
    function goToPage(page) { goToSpread(spreadOf(page)) }

    /// Jumps without turning: Home / End, and coming back from the reader
    function goToSpread(s) {
        flip.finish()
        spread = Math.max(0, Math.min(s, spreadCount - 1))
    }

    /// Turns one spread forward (1) or back (-1), swinging the page over the spine
    function turn(delta) {
        flip.finish() // a second turn while one is running: land the first at once
        const target = spread + delta
        if (target < 0 || target >= spreadCount)
            return
        const now = pagesOf(spread), next = pagesOf(target)
        flip.forward = delta > 0
        // The page that swings: front is the side you see now, back is what lands on the other side
        flip.frontPage = flip.forward ? now[1] : now[0]
        flip.backPage = flip.forward ? next[0] : next[1]
        // Underneath: the side that stays, and the side that the swinging page uncovers
        under.leftPage = flip.forward ? now[0] : next[0]
        under.rightPage = flip.forward ? next[1] : now[1]
        flip.target = target
        flip.running = true
    }

    // One page slot is as big as the largest page, scaled so a whole spread fits the window
    readonly property real margin: 24
    readonly property real scale: pageCount === 0 ? 1
        : Math.min((width - margin * 2) / (2 * maxSize.width), (height - margin * 2) / maxSize.height)
    readonly property real slotWidth: maxSize.width * scale
    readonly property real slotHeight: maxSize.height * scale

    Shortcut { sequences: [StandardKey.MoveToPreviousPage]; enabled: book.visible; onActivated: book.turn(-1) }
    Shortcut { sequences: [StandardKey.MoveToNextPage]; enabled: book.visible; onActivated: book.turn(1) }
    Shortcut { sequences: ["Home", StandardKey.MoveToStartOfDocument]; enabled: book.visible; onActivated: book.goToSpread(0) }
    Shortcut { sequences: ["End", StandardKey.MoveToEndOfDocument]; enabled: book.visible; onActivated: book.goToSpread(book.spreadCount - 1) }

    Item {
        id: spine // the book's centre line: every page is placed from here
        x: book.width / 2
        y: (book.height - book.slotHeight) / 2
        width: 0
        height: book.slotHeight

        // The spread at rest, or what lies under a page while it turns
        Item {
            id: under
            property int leftPage: book.pages[0]
            property int rightPage: book.pages[1]
            Page { x: -book.slotWidth; page: under.leftPage; leftSide: true; onClicked: book.turn(-1) }
            Page { x: 0; page: under.rightPage; leftSide: false; onClicked: book.turn(1) }
        }

        // The fold: the paper darkens toward the spine, on both pages
        Rectangle {
            visible: under.leftPage >= 0 && under.rightPage >= 0
            x: -width / 2
            width: Math.min(64, book.slotWidth * 0.16)
            height: parent.height
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: "transparent" }
                GradientStop { position: 0.42; color: Qt.rgba(0, 0, 0, 0.10) }
                GradientStop { position: 0.5; color: Qt.rgba(0, 0, 0, 0.22) }
                GradientStop { position: 0.58; color: Qt.rgba(0, 0, 0, 0.10) }
                GradientStop { position: 1.0; color: "transparent" }
            }
        }

        // The page that swings over the spine. Forward it starts on the right and lands on the left.
        Flipable {
            id: flip
            property bool forward: true
            property int frontPage: -1
            property int backPage: -1
            property int target: 0
            property bool running: false
            property real angle: 0 // 0 lying where it started, 180 landed on the other side
            visible: running
            x: forward ? 0 : -book.slotWidth
            width: book.slotWidth
            height: book.slotHeight
            // A page in the air shades its own face: darkest when it stands upright
            readonly property real lift: Math.sin(angle * Math.PI / 180)

            front: Page { page: flip.frontPage; leftSide: !flip.forward; shade: flip.lift * 0.35 }
            back: Page { page: flip.backPage; leftSide: flip.forward; shade: flip.lift * 0.35 }
            transform: Rotation {
                origin.x: flip.forward ? 0 : flip.width // the spine
                origin.y: flip.height / 2
                axis { x: 0; y: 1; z: 0 }
                angle: flip.forward ? -flip.angle : flip.angle
            }

            function finish() {
                if (!running)
                    return
                swing.stop()
                book.spread = target
                running = false
                angle = 0
                under.leftPage = Qt.binding(() => book.pages[0])
                under.rightPage = Qt.binding(() => book.pages[1])
            }
            onRunningChanged: if (running) swing.restart()

            NumberAnimation on angle {
                id: swing
                running: false
                from: 0; to: 180
                duration: Kirigami.Units.veryLongDuration // 0 when animations are off in System Settings
                easing.type: Easing.InOutCubic // lifts slowly, falls slowly, like a real page
                onFinished: flip.finish()
            }
        }

        // The page's shadow on the paper it is about to cover, strongest just before it lands
        Rectangle {
            visible: flip.running
            x: flip.forward ? -book.slotWidth : 0
            width: book.slotWidth
            height: book.slotHeight
            opacity: flip.angle > 90 ? (1 - flip.lift) * 0.25 : flip.lift * 0.12
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: flip.forward ? "transparent" : "black" }
                GradientStop { position: 1.0; color: flip.forward ? "black" : "transparent" }
            }
        }
    }

    // The pages of the spread before and the two after, drawn now so a turn has them ready (they are the
    // eight pages from 2·spread−3 on). Each page keeps its slot, number modulo 8: a turn moves only two slots.
    // Were every slot to shift, a page would for a moment belong to none, and Qt's small cache of unused
    // pictures would drop it just before the turn needs it.
    Item {
        visible: false
        Repeater {
            model: 8
            Page {
                required property int index
                readonly property int first: 2 * book.spread - 3
                readonly property int ahead: first + ((index - first) % 8 + 8) % 8
                page: ahead >= 0 && ahead < book.pageCount ? ahead : -1
                leftSide: page % 2 === 1
            }
        }
    }

    // The wheel turns pages: a notch, or a whole touchpad swipe's worth of small steps, is one page.
    // A sideways swipe turns too: left to go forward, as you push a page.
    WheelHandler {
        target: null
        acceptedModifiers: Qt.NoModifier
        property real pending
        onWheel: event => {
            const step = Math.abs(event.angleDelta.x) > Math.abs(event.angleDelta.y) ? event.angleDelta.x : event.angleDelta.y
            pending += step
            if (Math.abs(pending) >= 120) {
                book.turn(pending > 0 ? -1 : 1)
                pending = 0
            }
        }
    }

    // One side of a spread: the page sits against the spine, an empty side stays blank
    component Page: Item {
        id: slot
        property int page
        property bool leftSide
        property real shade // 0..1 darkening, for a page in the air
        signal clicked
        readonly property size points: page >= 0 ? book.pageSize(page) : Qt.size(0, 0)
        width: book.slotWidth
        height: book.slotHeight
        TapHandler { enabled: slot.page >= 0; onTapped: slot.clicked() }
        HoverHandler { enabled: slot.page >= 0; cursorShape: Qt.PointingHandCursor }

        Image {
            id: image
            visible: slot.page >= 0
            anchors.right: slot.leftSide ? parent.right : undefined
            anchors.left: slot.leftSide ? undefined : parent.left
            anchors.verticalCenter: parent.verticalCenter
            width: slot.points.width * book.scale
            height: slot.points.height * book.scale
            asynchronous: true
            // Cached, and the spreads around are drawn ahead (see `ahead`): a turn shows pages already drawn,
            // not blank paper waiting for the renderer.
            cache: true
            // Waits for the size too: asked before it, the renderer would draw a picture nobody uses
            source: slot.page >= 0 && sourceSize.width > 0 ? book.pageSource(slot.page) : ""
            // picture pixels per page unit, capped at 16 Mpx a page like the reader
            readonly property real wanted: Math.min(book.scale * Screen.devicePixelRatio, book.maxDensity,
                                                     Math.sqrt(16e6 / Math.max(1, slot.points.width * slot.points.height)))
            // Pixels per point, kept while the window or the side panel changes size: a page shown a bit smaller
            // uses the sharper picture it has, and only a page grown past it is drawn again, once the size settles.
            property real density
            onWantedChanged: if (!density) density = wanted; else settle.restart()
            Component.onCompleted: density = wanted
            Timer { id: settle; interval: 250; onTriggered: if (parent.wanted > parent.density * 1.1 || parent.wanted < parent.density / 2) parent.density = parent.wanted }
            sourceSize: Qt.size(Math.round(slot.points.width * density), Math.round(slot.points.height * density))
            layer.enabled: true
            layer.effect: MultiEffect { // the paper lifts off the window a little
                shadowEnabled: true
                shadowVerticalOffset: 3
                shadowBlur: 0.5
                shadowOpacity: 0.3
            }
        }
        Rectangle {
            anchors.fill: image
            visible: slot.shade > 0 && slot.page >= 0
            color: "black"
            opacity: slot.shade
        }
    }
}
