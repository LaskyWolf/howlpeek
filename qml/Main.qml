// SPDX-License-Identifier: GPL-3.0-or-later
// The HowlPeek window: the preview, previous/next arrows, and the file bar at the bottom.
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
    minimumWidth: 640
    minimumHeight: 420
    width: Kirigami.Units.gridUnit * 36
    height: Kirigami.Units.gridUnit * 26
    property bool sideOpen: false // the side panel; every new launch starts with it closed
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
            // the toolbars and the file bar around the content keep their size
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
                    win.sideOpen = false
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
        win.sideOpen = Qt.application.arguments.includes("--side") // for tests: snapshot the side panel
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
    Shortcut { sequences: ["I", "C"]; onActivated: win.sideOpen = !win.sideOpen }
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
    Item {
        id: frame
        anchors.fill: parent
        Rectangle { anchors.fill: parent; color: Kirigami.Theme.backgroundColor } // painted here too, so a snapshot shows it
    }

    // The window: the tool rail on the left, the header over the preview, the side panel sliding in on the right.
    // A view fills the rail, the header's left side and the preview's bottom-right corner through its optional
    // `railTools`, `headerTools` and `cornerTools` components; the window keeps the file, Open and Info.
    readonly property color edge: Qt.alpha(Kirigami.Theme.textColor, 0.3) // the lines between the parts
    readonly property int panelWidth: 330

    RowLayout {
        id: root
        parent: frame
        anchors.fill: parent
        spacing: 0

        Rectangle {
            id: rail
            Layout.fillHeight: true
            implicitWidth: 52
            visible: peek.path !== ""
            color: Kirigami.ColorUtils.tintWithAlpha(Kirigami.Theme.backgroundColor, Kirigami.Theme.textColor, 0.04)
            Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: win.edge }

            ColumnLayout {
                anchors.fill: parent
                anchors.topMargin: 6
                anchors.bottomMargin: 8
                spacing: 4

                Loader {
                    id: railTools
                    Layout.alignment: Qt.AlignHCenter
                    sourceComponent: preview.item?.railTools ?? null
                    onLoaded: arrive.start(this) // a new kind of file brings its own tools: they slide in
                }
                Item { Layout.fillHeight: true }
                RailButton {
                    name: "documentinfo"
                    tip: "Details and tools (I)"
                    checked: win.sideOpen
                    onClicked: win.sideOpen = !win.sideOpen
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // What the current tool offers on the left; the file, which drags into other apps, and Open on the right
            Item {
                id: header
                Layout.fillWidth: true
                Layout.rightMargin: win.sideOpen ? win.panelWidth : 0
                implicitHeight: 50
                visible: peek.path !== ""
                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: win.edge }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    anchors.bottomMargin: 1
                    spacing: 10

                    Loader {
                        id: headerTools
                        Layout.fillWidth: true
                        Layout.preferredWidth: 0 // the file gets its room first, the tools take the rest
                        sourceComponent: preview.item?.headerTools ?? null
                        onLoaded: arrive.start(this)
                    }
                    Item { Layout.fillWidth: true; visible: !headerTools.item }

                    Kirigami.Icon {
                        implicitWidth: 28
                        implicitHeight: 28
                        source: peek.icon
                        Drag.dragType: Drag.Automatic
                        Drag.supportedActions: Qt.CopyAction | Qt.LinkAction // never Move: dropping must not take the file away
                        Drag.mimeData: ({ "text/uri-list": peek.source.toString() })
                        Drag.active: dragHandler.active
                        DragHandler { id: dragHandler; target: null }
                        HoverHandler { id: dragHover; cursorShape: Qt.OpenHandCursor }
                        ToolTip.visible: dragHover.hovered && !dragHandler.active
                        ToolTip.text: "Drag the file into another app"
                    }
                    Label {
                        Layout.maximumWidth: Math.max(160, header.width * 0.42)
                        textFormat: Text.RichText
                        elide: Text.ElideRight
                        lineHeight: 0.95
                        // name, then type · size · place in the folder; a view's `status` and the window's notes join it
                        text: peek.details.replace("<br>", "<br><small>")
                            + (preview.item?.status ? "  ·  <i>" + preview.item.status + "</i>" : "")
                            + (noteLabel.text ? "  ·  <i>" + noteLabel.text + "</i>" : "") + "</small>"
                        Label { id: noteLabel; visible: false }
                        Timer { id: noteTimer; interval: 2000; onTriggered: noteLabel.text = "" }
                    }
                    Button {
                        text: "Open"
                        icon.name: "document-open"
                        highlighted: true // the one main action
                        focusPolicy: Qt.NoFocus // clicking it must not steal Space and the arrow keys
                        onClicked: { peek.openExternal(); win.close() }
                    }
                }
            }

            Item {
                id: previewArea
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.rightMargin: win.sideOpen ? win.panelWidth : 0
                clip: true

                Loader {
                    id: preview
                    anchors.fill: parent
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

            NavArrow { anchors.left: parent.left; iconName: "go-previous"; tip: "Previous file (←)"; onClicked: win.leaveThen(() => peek.step(-1)) }
            NavArrow { anchors.right: parent.right; iconName: "go-next"; tip: "Next file (→)"; onClicked: win.leaveThen(() => peek.step(1)) }

                // Zoom and the like, floating in the bottom-right corner
                Rectangle {
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.margins: 12
                    z: 2
                    visible: !!cornerTools.item
                    width: cornerTools.implicitWidth + 8
                    height: cornerTools.implicitHeight + 8
                    radius: 10
                    color: Qt.alpha(Kirigami.Theme.backgroundColor, 0.92)
                    border.color: win.edge
                    Loader {
                        id: cornerTools
                        anchors.centerIn: parent
                        sourceComponent: preview.item?.cornerTools ?? null
                        onLoaded: arrive.start(this)
                    }
                }
            }
        }
    }

    // The side panel slides in from the right edge, over the space the preview makes for it
    Item {
        id: sideBox
        parent: frame
        anchors.right: parent.right
        width: win.panelWidth
        height: parent.height
        z: 2 // over the right-click area
        clip: true
        visible: shift.x < width

        SidePanel {
            id: sidePanel
            width: parent.width
            height: parent.height
            transform: Translate {
                id: shift
                x: win.sideOpen ? 0 : sideBox.width
                Behavior on x { NumberAnimation { duration: Kirigami.Units.longDuration; easing.type: Easing.OutCubic } }
            }
            source: peek.source
            icon: peek.icon
            picture: peek.kind === "image"
            onOpenFile: path => peek.open(path)
            Rectangle { x: 0; width: 1; height: parent.height; color: win.edge }
        }
    }
    // Filled only while open: browsing with the panel closed reads nothing
    Binding { target: sidePanel; property: "path"; value: peek.path; when: win.sideOpen; restoreMode: Binding.RestoreNone }

    // New tools arrive: they fade in and rise a few pixels, once per new kind of file
    QtObject {
        id: arrive
        function start(loader) {
            if (!loader.item)
                return
            loader.item.opacity = 0
            arriveAnim.createObject(win, { target: loader.item }).start()
        }
    }
    Component {
        id: arriveAnim
        NumberAnimation {
            property: "opacity"
            to: 1
            duration: Kirigami.Units.longDuration
            easing.type: Easing.OutCubic
            onFinished: destroy()
        }
    }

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
        property string iconName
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
                Kirigami.Icon {
                    anchors.centerIn: parent
                    width: 20
                    height: 20
                    source: iconName
                }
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
