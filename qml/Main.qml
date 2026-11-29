// SPDX-License-Identifier: GPL-3.0-or-later
// The HowlPeek window, laid out like an app's page in HowlStore: the file's icon, name and the Open button on top,
// the preview with its tools below, and under it the Details section, which the Details button shows and hides.
import QtCore
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import org.kde.kirigami as Kirigami
import com.howlpeek

ApplicationWindow {
    id: win
    title: peek.path.split("/").pop()
    minimumWidth: 720
    minimumHeight: 580
    width: Kirigami.Units.gridUnit * 36
    height: Kirigami.Units.gridUnit * 26
    property bool detailsOpen: false // the Details section; every new launch starts with it closed
    readonly property bool editing: preview.item?.editing ?? false // an editor has its own tools and takes the room
    // How much of the Details section shows, 0 to 1: it opens upwards and the preview shrinks with it.
    // Its full height depends on the window alone, so the preview keeps its size from file to file.
    property real detailsReveal: detailsOpen && !editing && peek.path !== "" ? 1 : 0
    Behavior on detailsReveal { NumberAnimation { duration: Kirigami.Units.longDuration; easing.type: Easing.OutCubic } }
    readonly property bool compact: visibility === Window.FullScreen // full screen is for the file: a small header
    readonly property int gutter: compact ? 12 : 28
    property bool reading // a folder's pictures shown as a comic instead of as icons

    // Whether you left the window maximized, in the [window] group of howlpeek.conf
    Settings {
        id: settings
        location: StandardPaths.writableLocation(StandardPaths.ConfigLocation) + "/howlpeek/howlpeek.conf"
        category: "window"
        property bool maximized
    }

    // Every new file resizes the window to fit it: a picture, video or PDF page at 100%, shrunk to stay
    // within most of the screen; anything else at a reading size. Zooming or turning the view later never
    // resizes, and neither does a maximized or full-screen window.
    property bool fitPending
    function fit() {
        if (!fitPending)
            return
        if (visibility === Window.Maximized || visibility === Window.FullScreen) {
            fitPending = false
            return
        }
        const item = preview.item
        const maxWidth = Screen.desktopAvailableWidth * 0.8, maxHeight = Screen.desktopAvailableHeight * 0.85
        let w = Kirigami.Units.gridUnit * 52, h = Kirigami.Units.gridUnit * 40 // text, tables, folders…
        if (peek.kind === "" || peek.kind === "other" || peek.problem) {
            w = Kirigami.Units.gridUnit * 36 // just an icon or a message
            h = Kirigami.Units.gridUnit * 26
        } else if (item?.natural !== undefined) {
            const content = item.natural
            if (content.width <= 0 || content.height <= 0 || item.stage.width <= 0)
                return // still loading: naturalChanged calls again
            // the header and the toolbar around the content keep their size
            const aroundW = width - item.stage.width, aroundH = height - item.stage.height
            const scale = Math.min(1, (maxWidth - aroundW) / content.width, (maxHeight - aroundH) / content.height)
            w = content.width * scale + aroundW
            h = content.height * scale + aroundH
        }
        fitPending = false
        width = Math.round(Math.max(minimumWidth, Math.min(w, maxWidth)))
        height = Math.round(Math.max(minimumHeight, Math.min(h, maxHeight)))
    }
    Connections {
        target: preview.item
        ignoreUnknownSignals: true
        function onNaturalChanged() { win.fit() }
    }

    Peek {
        id: peek
        onPathChanged: {
            win.reading = false
            win.fitPending = true
            Qt.callLater(win.fit) // once the view for the new kind is made
        }
        onReceived: (path, token) => {
            if (path === "--quit") {
                Qt.quit()
            } else if (win.visible && path === peek.path) {
                win.close() // Space on the same file again closes, like Sushi
            } else {
                peek.activate(token)
                win.showAndRaise()
                win.leaveThen(() => {
                    win.detailsOpen = false
                    peek.open(path)
                })
            }
        }
    }

    // The PDF editor may have saved into the file: its size changed
    Connections {
        target: preview.item
        ignoreUnknownSignals: true
        function onEditingChanged() { peek.refreshDetails() }
    }

    function showAndRaise() {
        show()
        raise()
        requestActivate()
    }

    /// Runs `action` once the view lets go: the PDF editor asks about unsaved drawings first.
    function leaveThen(action) {
        if (preview.item?.setEditing?.(false, action) !== false)
            action()
    }

    function note(text) {
        noteLabel.text = text
        noteTimer.restart()
    }

    Component.onCompleted: {
        peek.start()
        if (settings.maximized)
            showMaximized()
        showAndRaise()
        // For tests: howlpeek-window FILE --snapshot=OUT.png saves the window and quits
        const snapshot = Qt.application.arguments.find(a => a.startsWith("--snapshot="))
        if (snapshot)
            snapshotTimer.file = snapshot.slice(11)
        win.detailsOpen = Qt.application.arguments.includes("--details") // for tests: snapshot the Details section
    }

    Timer {
        id: snapshotTimer
        property string file
        running: file !== ""
        interval: 1500
        onTriggered: frame.grabToImage(result => { result.saveToFile(file); Qt.quit() })
    }

    // Stay running hidden: the next file shows up instantly instead of starting the app again
    onClosing: close => {
        close.accepted = false
        if (preview.item?.setEditing?.(false, () => win.close()) === false)
            return // the PDF editor asks about unsaved drawings first
        if (visibility !== Window.FullScreen) // full screen keeps the size you had before
            settings.maximized = visibility === Window.Maximized
        hide()
        peek.clear() // free the preview's memory while hidden
    }

    Shortcut { sequences: ["Space", "Q"]; onActivated: win.close() }
    Shortcut { sequence: "Escape"; onActivated: win.visibility === Window.FullScreen ? win.showNormal() : win.close() }
    Shortcut { sequence: "Return"; onActivated: { peek.openExternal(); win.close() } }
    Shortcut { sequence: "Left"; onActivated: peek.step(-1) }
    Shortcut { sequence: "Right"; onActivated: peek.step(1) }
    // ↑ / ↓ go to files too, unless the view claims them (slides): stepVertical(delta) returns true
    Shortcut { sequence: "Up"; onActivated: preview.item?.stepVertical?.(-1) || peek.step(-1) }
    Shortcut { sequence: "Down"; onActivated: preview.item?.stepVertical?.(1) || peek.step(1) }
    Shortcut {
        sequences: [StandardKey.Copy]
        onActivated: {
            if (!preview.item?.copySelection?.()) { // selected text first, else the file
                peek.copyFile()
                win.note("copied")
            }
        }
    }
    Shortcut { sequence: "Ctrl+Shift+C"; onActivated: { peek.copyPath(); win.note("path copied") } }
    Shortcut { sequence: "F2"; onActivated: renameDialog.open() }
    Shortcut { sequences: [StandardKey.Delete]; onActivated: win.trash() }
    Shortcut { sequences: ["I", "C"]; onActivated: win.detailsOpen = !win.detailsOpen }
    Shortcut { sequence: "F11"; onActivated: win.visibility === Window.FullScreen ? win.showNormal() : win.showFullScreen() }

    function trash() {
        const name = title
        if (!peek.trash())
            win.note("couldn't move “" + name + "” to the Trash")
        else if (peek.kind === "")
            win.close()
        else
            win.note("“" + name + "” moved to the Trash")
    }

    // Holds everything the window shows: the window's own content item can't be grabbed for --snapshot
    Item { id: frame; anchors.fill: parent }

    ColumnLayout {
        id: root
        parent: frame
        anchors.fill: parent
        spacing: 0

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: win.compact ? 8 : 16
            Layout.bottomMargin: win.compact ? 4 : 12
            Layout.leftMargin: win.gutter
            Layout.rightMargin: win.gutter
            spacing: win.compact ? 10 : 18
            visible: peek.path !== "" // no file, nothing to drag or open

            // Drag it into another app to hand over the file
            Item {
                implicitWidth: win.compact ? 36 : 72
                implicitHeight: implicitWidth
                Kirigami.Icon {
                    anchors.fill: parent
                    visible: thumbnail.status !== Image.Ready
                    source: peek.icon
                }
                Image {
                    id: thumbnail
                    anchors.fill: parent
                    // once the preview has loaded, so it never waits for this one
                    source: peek.kind === "image" && preview.item?.natural?.width > 0 ? peek.picture : ""
                    sourceSize: Qt.size(144, 144) // decodes only a small copy
                    asynchronous: true
                    autoTransform: true
                    fillMode: Image.PreserveAspectFit
                }
                HoverHandler { id: iconHover; cursorShape: Qt.OpenHandCursor }
                ToolTip.visible: iconHover.hovered && !dragHandler.active
                ToolTip.text: "Drag the file into another app"
                Drag.dragType: Drag.Automatic
                Drag.supportedActions: Qt.CopyAction | Qt.LinkAction // never Move: dropping must not take the file away
                Drag.mimeData: ({ "text/uri-list": peek.source.toString() })
                Drag.active: dragHandler.active
                DragHandler { id: dragHandler; target: null }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2
                Label {
                    Layout.fillWidth: true
                    text: win.title
                    textFormat: Text.PlainText
                    elide: Text.ElideMiddle // the extension stays readable
                    font.pointSize: win.compact ? 12 : 23
                    font.bold: true
                }
                Label {
                    Layout.fillWidth: true
                    textFormat: Text.StyledText
                    elide: Text.ElideRight
                    opacity: 0.75
                    // a view's `status` ("loading full preview…") shows here too
                    text: peek.details + (preview.item?.status ? "  ·  <i>" + preview.item.status + "</i>" : "") + (noteLabel.text ? "  ·  <i>" + noteLabel.text + "</i>" : "")
                    Label { id: noteLabel; visible: false }
                    Timer { id: noteTimer; interval: 2000; onTriggered: noteLabel.text = "" }
                }
            }

            ActionButton {
                visible: !win.editing
                name: "info"
                label: "Details"
                tip: (win.detailsOpen ? "Hide" : "Show") + " details and tools (I)"
                checked: win.detailsOpen
                onClicked: win.detailsOpen = !win.detailsOpen
            }
            ActionButton {
                visible: !win.editing
                name: "external-link"
                label: "Open"
                tip: "Open with the default app (Return)"
                onClicked: { peek.openExternal(); win.close() }
            }
        }

        Item {
            id: previewArea
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true

            Loader {
                id: preview
                anchors.fill: parent
                anchors.leftMargin: win.gutter
                anchors.rightMargin: win.gutter
                anchors.bottomMargin: win.compact ? 8 : 20
                sourceComponent: ({ image: imageView, text: textView, font: fontView, audio: mediaView, video: mediaView, sheet: sheetView, pdf: pdfView, comic: comicView, folder: win.reading ? comicView : folderView, archive: archiveView, office: officeView, model: modelView, markdown: htmlView, html: htmlView, other: iconView })[peek.kind] ?? null
            }

            // Started from the app menu, with no file: say it works and where previews come from
            Kirigami.PlaceholderMessage {
                anchors.centerIn: parent
                width: parent.width - Kirigami.Units.gridUnit * 4
                visible: peek.path === ""
                icon.name: "howlpeek"
                text: "HowlPeek is installed and working"
                explanation: "Select a file in Dolphin and press Space, or right-click it and choose Quick Preview."
            }

            // A file that can't be read, or a preview that failed: say why instead of an empty view
            Kirigami.PlaceholderMessage {
                anchors.centerIn: parent
                width: parent.width - Kirigami.Units.gridUnit * 4
                readonly property string reason: peek.problem || (preview.item?.failure ?? "")
                visible: reason !== ""
                icon.name: peek.icon
                text: "This file can't be previewed"
                explanation: reason
            }

            // Decoded ahead on worker threads, so flipping to the neighbours is instant
            Repeater {
                model: [peek.previous, peek.next]
                Image { visible: false; asynchronous: true; source: modelData }
            }

            NavArrow { anchors.left: parent.left; glyph: "chevron-left"; tip: "Previous file (←)"; onClicked: win.leaveThen(() => peek.step(-1)) }
            NavArrow { anchors.right: parent.right; glyph: "chevron-right"; tip: "Next file (→)"; onClicked: win.leaveThen(() => peek.step(1)) }
        }

        Item {
            id: detailsArea
            readonly property real full: Math.min(Kirigami.Units.gridUnit * 16, Math.round(win.height * 0.4))
            Layout.fillWidth: true
            Layout.leftMargin: win.gutter
            Layout.rightMargin: win.gutter
            Layout.preferredHeight: full * win.detailsReveal
            visible: win.detailsReveal > 0
            clip: true
            FileDetails {
                id: fileDetails
                width: parent.width
                height: detailsArea.full - (win.compact ? 8 : 20) // the room under it
                onOpenFile: path => peek.open(path)
            }
        }
    }
    // Filled only while open: browsing with the section closed reads nothing
    Binding { target: fileDetails; property: "path"; value: peek.path; when: win.detailsOpen; restoreMode: Binding.RestoreNone }

    // Right-click anywhere: the file menu. Only the right button is taken; everything else reaches the preview.
    MouseArea {
        parent: frame
        anchors.fill: root
        z: 1
        acceptedButtons: Qt.RightButton
        onPressed: mouse => {
            // a text field keeps its own menu (Cut, Copy, Paste)
            for (let item = root, p = Qt.point(mouse.x, mouse.y), child; (child = item.childAt(p.x, p.y)); item = child) {
                p = item.mapToItem(child, p.x, p.y)
                if (child instanceof TextInput) {
                    mouse.accepted = false
                    return
                }
            }
            fileMenu.popup()
        }
    }
    FileMenu { id: fileMenu; win: win; peek: peek; view: preview.item; onRenameRequested: renameDialog.open() }

    component NavArrow: AbstractButton {
        property string glyph
        property string tip
        anchors.verticalCenter: parent.verticalCenter
        width: 56
        height: 112 // a generous target, while the drawn circle stays small
        visible: peek.count > 1 && !preview.item?.flying // a 3D view's mouse steers the flight
        focusPolicy: Qt.NoFocus
        opacity: hovered ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: 150 } }
        ToolTip.visible: hovered
        ToolTip.text: tip
        contentItem: Item {
            Rectangle {
                anchors.centerIn: parent
                width: 40
                height: 40
                radius: 20
                color: Qt.alpha(palette.window, 0.88)
                border.color: Qt.alpha(palette.mid, 0.47)
                Lucide { anchors.centerIn: parent; name: glyph }
            }
        }
        background: null
    }

    Component { id: imageView; ImageView { source: peek.picture; path: peek.path } }
    Component { id: sheetView; SheetView { path: peek.path } }
    Component { id: folderView; FolderView { path: peek.path; onOpened: path => peek.open(path); onRead: win.reading = true } }
    Component { id: comicView; ComicView { path: peek.path; folder: peek.kind === "folder"; onBack: win.reading = false } }
    Component { id: archiveView; ArchiveView { path: peek.path } }
    Component { id: modelView; ModelView { path: peek.path } }

    Component { id: fontView; FontView { source: peek.source; icon: peek.icon } }
    Component { id: mediaView; MediaView { source: peek.source; audio: peek.kind === "audio"; icon: peek.icon } }

    Component { id: textView; TextView { text: peek.text; name: win.title } }
    Component { id: htmlView; TextView { text: peek.text; format: "html"; baseUrl: peek.source } } // Markdown arrives as HTML too
    Component { id: pdfView; PdfView { source: peek.source } }
    Component { id: officeView; OfficeView { path: peek.path; icon: peek.icon } }

    Component {
        id: iconView
        Item {
            Kirigami.Icon {
                anchors.centerIn: parent
                visible: !peek.problem // the window's message shows the icon then
                width: 128
                height: 128
                source: peek.icon
            }
        }
    }

    Dialog {
        id: renameDialog
        title: "Rename"
        anchors.centerIn: parent
        modal: true
        standardButtons: Dialog.Ok | Dialog.Cancel
        onAboutToShow: {
            const name = win.title
            const dot = name.lastIndexOf(".")
            nameField.text = name
            nameField.select(0, dot > 0 ? dot : name.length) // like Dolphin: the extension stays unselected
            nameField.forceActiveFocus()
        }
        onAccepted: {
            const error = peek.rename(nameField.text)
            if (error)
                win.note(error)
        }
        TextField { id: nameField; implicitWidth: 360; onAccepted: renameDialog.accept() }
    }
}
