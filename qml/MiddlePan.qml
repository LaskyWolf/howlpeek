// SPDX-License-Identifier: GPL-3.0-or-later
// Hold the middle mouse button (the wheel) and drag to move a Flickable's content, like grabbing the page.
// Used by PdfReader.qml, Strip.qml and PdfEditor.qml.
import QtQuick

DragHandler {
    required property Flickable view // not `flick`: PdfEditor.qml names its Flickable that
    property point start // the content's position when the button went down

    acceptedButtons: Qt.MiddleButton
    target: null
    cursorShape: Qt.ClosedHandCursor
    onActiveChanged: if (active) start = Qt.point(view.contentX, view.contentY)
    // Scene positions, not `translation`: the handler may sit on content that moves while it drags
    onCentroidChanged: {
        if (!active)
            return
        const dx = centroid.scenePosition.x - centroid.scenePressPosition.x
        const dy = centroid.scenePosition.y - centroid.scenePressPosition.y
        view.contentX = Math.max(view.originX, Math.min(start.x - dx, view.originX + view.contentWidth - view.width))
        view.contentY = Math.max(view.originY, Math.min(start.y - dy, view.originY + view.contentHeight - view.height))
    }
}
