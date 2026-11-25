// SPDX-License-Identifier: GPL-3.0-or-later
// The image editor (E on a picture), with Gwenview's tools: turn, mirror, flip, crop, straighten, resize,
// red eye, plus brightness / contrast / saturation / gamma and annotations (pen, line, arrow, rectangle,
// ellipse, text, numbered markers, blur). Every edit is kept in memory with undo and redo (rust/edit.rs);
// Save writes the picture, Save as a copy. Leaving with unsaved edits asks first.
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Effects
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import com.howlpeek

FocusScope {
    id: editor
    property string path
    property string status
    signal done
    signal saved(string path) // the picture on disk changed

    ImageEdit { id: edit }
    Component.onCompleted: {
        if (!edit.load(path))
            status = "This picture can't be edited"
        forceActiveFocus()
        const test = Qt.application.arguments.find(a => a.startsWith("--edit-mode=")) // for tests: snapshot a mode
        if (test)
            setMode(test.slice(12))
    }
    onStatusChanged: if (status) statusTimer.restart()
    Timer { id: statusTimer; interval: 3000; onTriggered: editor.status = "" }

    // "", "crop", "straighten", "resize", "adjust", "redeye" or "annotate"
    property string mode
    function setMode(name) {
        cancel()
        mode = mode === name ? "" : name
        if (mode === "crop")
            crop.reset()
        if (mode === "resize")
            resize.reset()
        forceActiveFocus()
    }
    /// Leaves the mode without changing the picture
    function cancel() {
        if (mode === "adjust")
            edit.showCurrent()
        adjust.reset()
        straighten.angle = 0
        annotate.shapes = []
        annotate.typing = null
        mode = ""
    }
    /// Makes the mode's work an edit
    function apply() {
        if (mode === "crop")
            edit.crop(Math.round(crop.area.x), Math.round(crop.area.y), Math.round(crop.area.width), Math.round(crop.area.height))
        else if (mode === "straighten")
            edit.straighten(straighten.angle)
        else if (mode === "resize")
            edit.resize(resize.w, resize.h)
        else if (mode === "adjust")
            edit.adjust(adjust.brightness, adjust.contrast, adjust.saturation, adjust.gamma)
        else if (mode === "annotate") {
            annotate.commitTyping()
            if (annotate.shapes.length)
                edit.annotate(JSON.stringify(annotate.shapes))
        }
        cancel()
    }

    function undo() {
        if (mode === "annotate" && annotate.shapes.length)
            annotate.shapes = annotate.shapes.slice(0, -1) // the drawing not applied yet goes first
        else {
            cancel()
            edit.undo()
        }
    }
    function redo() {
        cancel()
        edit.redo()
    }

    /// Saves over the picture, or asks for a new name when its format can't be written
    function save(target) {
        apply()
        const error = edit.save(target)
        if (error) {
            status = "Couldn't save: " + error
            if (target === path)
                saveAs.open()
            return false
        }
        status = "Saved " + target.split("/").pop()
        editor.saved(target)
        return true
    }

    /// True when it can go now; otherwise asks about unsaved edits and runs `then` after Save or Discard
    function leave(then) {
        if (!edit.dirty && !(mode === "annotate" && annotate.shapes.length))
            return true
        ask.then = then
        ask.open()
        return false
    }

    // The window's keys (arrows to the next file, Space to close) wait while you edit: leave with Done or Esc
    Keys.onShortcutOverride: event => event.accepted = true
    Keys.onPressed: event => {
        if (event.matches(StandardKey.SaveAs) || event.key === Qt.Key_S && event.modifiers === (Qt.ControlModifier | Qt.ShiftModifier))
            saveAs.open()
        else if (event.matches(StandardKey.Save))
            save(path)
        else if (event.matches(StandardKey.Redo) || event.key === Qt.Key_Y && event.modifiers & Qt.ControlModifier)
            redo()
        else if (event.matches(StandardKey.Undo))
            undo()
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
            apply()
        else if (event.key === Qt.Key_Escape)
            mode ? cancel() : done()
        else
            return
        event.accepted = true
    }

    // ---------------------------------------------------------------- the tools
    // A slim bar on top says what is shown and leaves; the tools live in the side panel (EditPanel.qml).

    RowLayout {
        id: bars
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: 4
        anchors.leftMargin: 12
        spacing: 2
        Label {
            Layout.fillWidth: true
            text: editor.status || `${edit.width} × ${edit.height} px` + (edit.dirty ? "  ·  edited" : "")
            elide: Text.ElideRight
            enabled: false // dimmed: information, not a control
        }
        Tool { name: "dialog-ok"; label: "Done"; tip: "Back to viewing (Esc)"; onClicked: editor.done() }
    }

    readonly property var modes: [["crop", "transform-crop", "Crop", "Cut away the edges"],
        ["straighten", "rotation-allowed", "Straighten", "Level a tilted horizon"],
        ["resize", "transform-scale", "Resize", "Change the size in pixels"],
        ["adjust", "color-management", "Adjust", "Brightness, contrast, saturation, gamma"],
        ["redeye", "redeyes", "Red eye", "Drag a box around each red eye"],
        ["annotate", "draw-freehand", "Annotate", "Arrows, shapes, text, numbers, blur"]]

    property Component panelTools: Component {
        EditPanel {
            title: "Edit picture"
            subtitle: `${edit.width} × ${edit.height} px` + (edit.dirty ? "  ·  edited" : "")

            EditPanel.Heading { text: "Turn and flip"; Layout.topMargin: 4 }
            RowLayout {
                Layout.fillHeight: true
                Layout.verticalStretchFactor: 100 // the tools take the room first; the spacer below gets what they can't use
                spacing: 2
                EditPanel.Tile { name: "object-rotate-left"; text: "Left"; brief: true; tip: "Turn left"; onClicked: { editor.cancel(); edit.rotate(-1) } }
                EditPanel.Tile { name: "object-rotate-right"; text: "Right"; brief: true; tip: "Turn right"; onClicked: { editor.cancel(); edit.rotate(1) } }
                EditPanel.Tile { name: "object-flip-horizontal"; text: "Mirror"; brief: true; tip: "Mirror: left becomes right"; onClicked: { editor.cancel(); edit.mirror() } }
                EditPanel.Tile { name: "object-flip-vertical"; text: "Flip"; brief: true; tip: "Flip: top becomes bottom"; onClicked: { editor.cancel(); edit.flip() } }
            }

            EditPanel.Heading { text: "Tools" }
            GridLayout {
                Layout.fillHeight: true
                Layout.verticalStretchFactor: 100 // the tools take the room first; the spacer below gets what they can't use
                columns: 2
                columnSpacing: 2
                rowSpacing: 2
                Repeater {
                    model: editor.modes
                    EditPanel.Tile {
                        required property var modelData
                        name: modelData[1]
                        text: modelData[2]
                        tip: modelData[3]
                        checked: editor.mode === modelData[0]
                        onClicked: editor.setMode(modelData[0])
                    }
                }
            }

            // The tool in use: its options, then Apply and Cancel
            EditPanel.Heading { visible: editor.mode !== ""; text: editor.modes.find(m => m[0] === editor.mode)?.[2] ?? "" }
            Loader {
                Layout.fillWidth: true
                Layout.fillHeight: item?.grows ?? false // a tool grid in the options grows like the others
                sourceComponent: ({ crop: cropOptions, straighten: straightenOptions, resize: resizeOptions, adjust: adjustOptions,
                                    redeye: redeyeOptions, annotate: annotateOptions })[editor.mode] ?? null
            }
            RowLayout {
                Layout.topMargin: 8
                visible: editor.mode !== ""
                Button {
                    Layout.fillWidth: true
                    visible: editor.mode !== "redeye"
                    text: "Apply"
                    icon.name: "dialog-ok-apply"
                    highlighted: true
                    focusPolicy: Qt.NoFocus
                    onClicked: editor.apply()
                }
                Button {
                    Layout.fillWidth: true
                    text: editor.mode === "redeye" ? "Close" : "Cancel"
                    icon.name: "dialog-cancel"
                    focusPolicy: Qt.NoFocus
                    onClicked: editor.cancel()
                }
            }

            Item { Layout.fillHeight: true; Layout.verticalStretchFactor: 1 }

            footer: [
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    EditPanel.Tile { Layout.fillHeight: false; name: "edit-undo"; text: "Undo"; tip: "Ctrl+Z"; enabled: edit.canUndo || annotate.shapes.length > 0; onClicked: editor.undo() }
                    EditPanel.Tile { Layout.fillHeight: false; name: "edit-redo"; text: "Redo"; tip: "Ctrl+Shift+Z"; enabled: edit.canRedo; onClicked: editor.redo() }
                },
                RowLayout {
                    Layout.fillWidth: true
                    Button { Layout.fillWidth: true; text: "Save as…"; icon.name: "document-save-as"; focusPolicy: Qt.NoFocus; onClicked: saveAs.open(); ToolTip.visible: hovered; ToolTip.text: "Keep the original, write a copy (Ctrl+Shift+S)" }
                    Button { Layout.fillWidth: true; text: "Save"; icon.name: "document-save"; highlighted: edit.dirty; enabled: edit.dirty; focusPolicy: Qt.NoFocus; onClicked: editor.save(editor.path); ToolTip.visible: hovered; ToolTip.text: "Write over the picture (Ctrl+S)" }
                }
            ]
        }
    }

    Component {
        id: cropOptions
        ColumnLayout {
            spacing: 6
            Label { text: "Shape"; enabled: false }
            RowLayout {
                ComboBox {
                    Layout.fillWidth: true
                    model: crop.ratios.map(r => r[0])
                    currentIndex: crop.ratioIndex
                    focusPolicy: Qt.NoFocus
                    onActivated: index => crop.setRatio(index, crop.portrait)
                }
                EditPanel.Tile {
                    Layout.fillWidth: false
                    enabled: crop.ratioIndex > 1
                    name: "object-rotate-right"
                    tip: crop.portrait ? "Make it landscape" : "Make it portrait"
                    onClicked: crop.setRatio(crop.ratioIndex, !crop.portrait)
                }
            }
            Label { text: `${Math.round(crop.area.width)} × ${Math.round(crop.area.height)} px · drag the frame or its handles`; enabled: false; wrapMode: Text.Wrap; Layout.fillWidth: true }
        }
    }
    Component {
        id: straightenOptions
        ColumnLayout {
            spacing: 2
            RowLayout {
                Label { text: "Angle"; enabled: false; Layout.fillWidth: true }
                Label { text: straighten.angle.toFixed(1) + "°"; font.features: { "tnum": 1 } }
            }
            Slider {
                Layout.fillWidth: true
                from: -45
                to: 45
                value: straighten.angle
                focusPolicy: Qt.NoFocus
                onMoved: straighten.angle = value
            }
            Label { text: "Line the horizon up with the grid."; enabled: false; wrapMode: Text.Wrap; Layout.fillWidth: true }
        }
    }
    Component {
        id: resizeOptions
        GridLayout {
            columns: 2
            columnSpacing: 8
            Label { text: "Width"; enabled: false }
            SpinBox { Layout.fillWidth: true; from: 1; to: 30000; value: resize.w; editable: true; onValueModified: resize.setWidth(value) }
            Label { text: "Height"; enabled: false }
            SpinBox { Layout.fillWidth: true; from: 1; to: 30000; value: resize.h; editable: true; onValueModified: resize.setHeight(value) }
            CheckBox { Layout.columnSpan: 2; text: "Keep the proportions"; checked: resize.locked; focusPolicy: Qt.NoFocus; onToggled: resize.locked = checked }
            Label { text: "Scale"; enabled: false }
            ComboBox {
                Layout.fillWidth: true
                model: ["25%", "50%", "75%", "150%", "200%"]
                displayText: "Pick a size…"
                focusPolicy: Qt.NoFocus
                onActivated: index => resize.setWidth(Math.round(edit.width * [0.25, 0.5, 0.75, 1.5, 2][index]))
            }
        }
    }
    Component {
        id: adjustOptions
        ColumnLayout {
            spacing: 2
            Repeater {
                model: [["Brightness", "brightness", -1, 1], ["Contrast", "contrast", -1, 1], ["Saturation", "saturation", -1, 1], ["Gamma", "gamma", 0.2, 3]]
                ColumnLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 0
                    RowLayout {
                        Label { text: modelData[0]; enabled: false; Layout.fillWidth: true }
                        Label { text: adjust[modelData[1]].toFixed(2); font.features: { "tnum": 1 } }
                    }
                    Slider {
                        Layout.fillWidth: true
                        from: modelData[2]
                        to: modelData[3]
                        value: adjust[modelData[1]]
                        focusPolicy: Qt.NoFocus
                        onMoved: { adjust[modelData[1]] = value; adjust.preview() }
                    }
                }
            }
            EditPanel.Tile { Layout.fillWidth: false; name: "edit-reset"; text: "Reset"; tip: "Back to the start"; onClicked: { adjust.reset(); adjust.preview() } }
        }
    }
    Component {
        id: redeyeOptions
        Label { text: "Drag a box around each red eye on the picture. Each box is fixed as you let go; Undo takes it back."; enabled: false; wrapMode: Text.Wrap }
    }
    Component {
        id: annotateOptions
        ColumnLayout {
            readonly property bool grows: true
            spacing: 6
            GridLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.verticalStretchFactor: 100 // the tools take the room first; the spacer below gets what they can't use
                columns: 4
                columnSpacing: 2
                rowSpacing: 2
                Repeater {
                    model: annotate.tools
                    EditPanel.Tile {
                        required property var modelData
                        name: modelData[1]
                        tip: modelData[2]
                        checked: annotate.tool === modelData[0]
                        onClicked: { annotate.commitTyping(); annotate.tool = modelData[0] }
                    }
                }
            }
            Label { text: "Color"; enabled: false; Layout.topMargin: 4 }
            Flow {
                Layout.fillWidth: true
                spacing: 2
                Repeater {
                    model: annotate.colors
                    EditPanel.Swatch { current: annotate.color === modelData; onClicked: annotate.color = modelData }
                }
            }
            Label { text: "Width and text size"; enabled: false; Layout.topMargin: 4 }
            ComboBox {
                Layout.fillWidth: true
                model: ["Thin", "Medium", "Thick"]
                currentIndex: annotate.widthIndex
                focusPolicy: Qt.NoFocus
                onActivated: index => annotate.widthIndex = index
            }
        }
    }

    // ---------------------------------------------------------------- the picture

    Item {
        id: stage
        anchors.fill: parent
        anchors.topMargin: bars.height
        clip: true

        // The picture as big as fits, never enlarged past 4×
        readonly property real scale: edit.width > 0 ? Math.min((width - 48) / edit.width, (height - 48) / edit.height, 4) : 1

        Item {
            id: canvas
            anchors.centerIn: parent
            width: edit.width * stage.scale
            height: edit.height * stage.scale
            clip: editor.mode === "straighten"

            Image {
                id: picture
                anchors.centerIn: parent
                width: parent.width
                height: parent.height
                source: edit.revision > 0 ? "image://editimage/" + edit.revision : ""
                cache: false
                smooth: true
                mipmap: true
                // Straightening turns it and zooms just enough that no corner shows: the cut Apply makes
                rotation: straighten.angle
                scale: straighten.cover
            }

            // A level grid over the picture while straightening; a rule-of-thirds grid inside the crop
            Grid {
                anchors.fill: parent
                visible: editor.mode === "straighten"
                columns: 1
                Repeater {
                    model: 8
                    Rectangle { width: canvas.width; height: canvas.height / 8; color: "transparent"; border.color: Qt.alpha("white", 0.35) }
                }
            }

            // ---- crop
            Item {
                id: crop
                anchors.fill: parent
                visible: editor.mode === "crop"
                readonly property var ratios: [["Free", 0], ["Original", -1], ["Square", 1], ["4:3", 4 / 3], ["3:2", 3 / 2], ["16:9", 16 / 9], ["5:4", 5 / 4]]
                property int ratioIndex: 0
                property bool portrait: edit.height > edit.width
                property rect area // in picture pixels
                property bool dragging
                readonly property real ratio: { // width / height, 0 when free
                    const r = ratios[ratioIndex][1]
                    if (r === -1)
                        return edit.width / edit.height
                    return r && portrait ? 1 / r : r
                }
                function reset() {
                    ratioIndex = 0
                    area = Qt.rect(0, 0, edit.width, edit.height)
                }
                /// The largest centered crop of that shape
                function setRatio(index, upright) {
                    ratioIndex = index
                    portrait = upright
                    if (!ratio)
                        return
                    let w = edit.width, h = w / ratio
                    if (h > edit.height) {
                        h = edit.height
                        w = h * ratio
                    }
                    area = Qt.rect((edit.width - w) / 2, (edit.height - h) / 2, w, h)
                }
                readonly property real s: stage.scale
                // The frame on screen, gliding to a new shape unless you drag it
                property real fx: area.x * s
                property real fy: area.y * s
                property real fw: area.width * s
                property real fh: area.height * s
                Behavior on fx { enabled: !crop.dragging; NumberAnimation { duration: Kirigami.Units.longDuration; easing.type: Easing.OutCubic } }
                Behavior on fy { enabled: !crop.dragging; NumberAnimation { duration: Kirigami.Units.longDuration; easing.type: Easing.OutCubic } }
                Behavior on fw { enabled: !crop.dragging; NumberAnimation { duration: Kirigami.Units.longDuration; easing.type: Easing.OutCubic } }
                Behavior on fh { enabled: !crop.dragging; NumberAnimation { duration: Kirigami.Units.longDuration; easing.type: Easing.OutCubic } }

                // the part cut away, dimmed
                Rectangle { color: "#a0000000"; x: 0; y: 0; width: parent.width; height: crop.fy }
                Rectangle { color: "#a0000000"; x: 0; y: crop.fy + crop.fh; width: parent.width; height: parent.height - y }
                Rectangle { color: "#a0000000"; x: 0; y: crop.fy; width: crop.fx; height: crop.fh }
                Rectangle { color: "#a0000000"; x: crop.fx + crop.fw; y: crop.fy; width: parent.width - x; height: crop.fh }

                Rectangle {
                    x: crop.fx
                    y: crop.fy
                    width: crop.fw
                    height: crop.fh
                    color: "transparent"
                    border.color: "white"
                    Repeater { // rule of thirds
                        model: 2
                        Item {
                            required property int index
                            anchors.fill: parent
                            Rectangle { x: parent.width * (index + 1) / 3; width: 1; height: parent.height; color: Qt.alpha("white", 0.4) }
                            Rectangle { y: parent.height * (index + 1) / 3; height: 1; width: parent.width; color: Qt.alpha("white", 0.4) }
                        }
                    }
                    DragHandler { // move the whole frame
                        id: mover
                        target: null
                        property rect start
                        onActiveChanged: { crop.dragging = active; start = crop.area }
                        onTranslationChanged: {
                            const dx = translation.x / crop.s, dy = translation.y / crop.s
                            crop.area = Qt.rect(Math.max(0, Math.min(edit.width - start.width, start.x + dx)),
                                                Math.max(0, Math.min(edit.height - start.height, start.y + dy)), start.width, start.height)
                        }
                        cursorShape: Qt.SizeAllCursor
                    }
                }

                // Eight handles: corners and edge middles. With a fixed shape, the height follows the width.
                Repeater {
                    model: [[0, 0], [0.5, 0], [1, 0], [1, 0.5], [1, 1], [0.5, 1], [0, 1], [0, 0.5]]
                    Rectangle {
                        required property var modelData
                        readonly property real hx: modelData[0]
                        readonly property real hy: modelData[1]
                        visible: !crop.ratio || (hx !== 0.5 && hy !== 0.5) // a fixed shape keeps only the corners
                        x: crop.fx + crop.fw * hx - width / 2
                        y: crop.fy + crop.fh * hy - height / 2
                        width: 16
                        height: 16
                        radius: 3
                        color: "white"
                        border.color: Qt.alpha("black", 0.5)
                        DragHandler {
                            target: null
                            property rect start
                            cursorShape: parent.hx === parent.hy || (parent.hx === 1 && parent.hy === 1) ? Qt.SizeFDiagCursor
                                : parent.hx === 0.5 ? Qt.SizeVerCursor : parent.hy === 0.5 ? Qt.SizeHorCursor : Qt.SizeBDiagCursor
                            onActiveChanged: { crop.dragging = active; start = crop.area }
                            onTranslationChanged: {
                                const dx = translation.x / crop.s, dy = translation.y / crop.s, hx = parent.hx, hy = parent.hy
                                let left = start.x, top = start.y, right = start.x + start.width, bottom = start.y + start.height
                                if (hx === 0) left = Math.max(0, Math.min(right - 8, left + dx))
                                if (hx === 1) right = Math.min(edit.width, Math.max(left + 8, right + dx))
                                if (hy === 0) top = Math.max(0, Math.min(bottom - 8, top + dy))
                                if (hy === 1) bottom = Math.min(edit.height, Math.max(top + 8, bottom + dy))
                                if (crop.ratio) { // the corner across stays put; the height follows the width
                                    let h = (right - left) / crop.ratio
                                    if (hy === 0) top = bottom - h
                                    else bottom = top + h
                                    if (top < 0 || bottom > edit.height) // out of the picture: shrink to fit
                                        return
                                }
                                crop.area = Qt.rect(left, top, right - left, bottom - top)
                            }
                        }
                    }
                }
            }

            // ---- red eye: drag a box, let go and it is fixed
            Item {
                anchors.fill: parent
                visible: editor.mode === "redeye"
                Rectangle {
                    id: eyeBox
                    visible: eyeDrag.active
                    color: Qt.alpha("white", 0.15)
                    border.color: "white"
                    radius: Math.min(width, height) / 2
                }
                DragHandler {
                    id: eyeDrag
                    target: null
                    enabled: editor.mode === "redeye"
                    onCentroidChanged: {
                        if (!active)
                            return
                        const a = centroid.pressPosition, b = centroid.position
                        eyeBox.x = Math.min(a.x, b.x)
                        eyeBox.y = Math.min(a.y, b.y)
                        eyeBox.width = Math.abs(b.x - a.x)
                        eyeBox.height = Math.abs(b.y - a.y)
                    }
                    onActiveChanged: if (!active && eyeBox.width > 2) {
                        const s = stage.scale
                        edit.redEye(Math.round(eyeBox.x / s), Math.round(eyeBox.y / s), Math.round(eyeBox.width / s), Math.round(eyeBox.height / s))
                    }
                }
            }

            // ---- annotations, drawn here as cpp/helpers.cpp annotate_pixels will draw them into the picture
            Item {
                id: annotate
                anchors.fill: parent
                visible: editor.mode === "annotate"
                readonly property var tools: [["pen", "draw-freehand", "Pen"], ["line", "draw-line", "Line"], ["arrow", "draw-arrow", "Arrow"],
                    ["rect", "draw-rectangle", "Rectangle"], ["ellipse", "draw-ellipse", "Ellipse"], ["text", "draw-text", "Text: click where it goes"],
                    ["number", "draw-number", "Numbered marker: click to place the next number"], ["blur", "blurfx", "Blur: hide faces, names, plates"]]
                readonly property var colors: ["#e93a3a", "#f39c1f", "#f6d32d", "#3bb54a", "#2f80ed", "#ffffff", "#1d1d1d"]
                property string tool: "arrow"
                property string color: colors[0]
                property int widthIndex: 1
                property var shapes: [] // the drawings not applied yet, in picture pixels
                property var current: null // the shape being drawn
                property var typing: null // [x, y] of a text being typed
                // A line width that looks the same on screen at any zoom: picture pixels per screen pixel
                readonly property real lineWidth: [2, 4, 8][widthIndex] / stage.scale
                onShapesChanged: board.requestPaint()
                onCurrentChanged: board.requestPaint()

                function point(p) { return [p.x / stage.scale, p.y / stage.scale] }
                function add(shape) { shapes = shapes.concat([shape]) }
                function commitTyping() {
                    if (typing && textField.text.trim())
                        add({ k: "text", c: color, w: lineWidth, p: [typing], t: textField.text })
                    typing = null
                    textField.clear()
                    editor.forceActiveFocus()
                }

                // Blur shows as the picture behind, blurred, inside its box
                Repeater {
                    model: annotate.shapes.concat(annotate.current ? [annotate.current] : []).filter(s => s.k === "blur")
                    Item {
                        required property var modelData
                        readonly property var a: modelData.p[0]
                        readonly property var b: modelData.p[modelData.p.length - 1]
                        x: Math.min(a[0], b[0]) * stage.scale
                        y: Math.min(a[1], b[1]) * stage.scale
                        width: Math.abs(b[0] - a[0]) * stage.scale
                        height: Math.abs(b[1] - a[1]) * stage.scale
                        clip: true
                        Image {
                            x: -parent.x
                            y: -parent.y
                            width: canvas.width
                            height: canvas.height
                            source: picture.source
                            cache: false
                            layer.enabled: true
                            layer.effect: MultiEffect { blurEnabled: true; blur: 1; blurMax: 32 }
                        }
                    }
                }

                Canvas {
                    id: board
                    anchors.fill: parent
                    onPaint: {
                        const ctx = getContext("2d"), s = stage.scale
                        ctx.reset()
                        ctx.lineCap = "round"
                        ctx.lineJoin = "round"
                        for (const shape of annotate.shapes.concat(annotate.current ? [annotate.current] : [])) {
                            const p = shape.p.map(q => [q[0] * s, q[1] * s]), w = shape.w * s
                            const [a, b] = [p[0], p[p.length - 1]]
                            ctx.strokeStyle = ctx.fillStyle = shape.c
                            ctx.lineWidth = w
                            ctx.beginPath()
                            if (shape.k === "pen") {
                                ctx.moveTo(a[0], a[1])
                                p.forEach(q => ctx.lineTo(q[0], q[1]))
                                ctx.stroke()
                            } else if (shape.k === "line" || shape.k === "arrow") {
                                ctx.moveTo(a[0], a[1])
                                ctx.lineTo(b[0], b[1])
                                ctx.stroke()
                                if (shape.k === "arrow") { // the same head as annotate_pixels
                                    const angle = Math.atan2(a[1] - b[1], a[0] - b[0]), head = (4 * shape.w + 8) * s
                                    ctx.beginPath()
                                    ctx.moveTo(b[0], b[1])
                                    for (const turn of [-25, 25]) {
                                        const t = angle + turn * Math.PI / 180
                                        ctx.lineTo(b[0] + head * Math.cos(t), b[1] + head * Math.sin(t))
                                    }
                                    ctx.closePath()
                                    ctx.fill()
                                    ctx.stroke()
                                }
                            } else if (shape.k === "rect") {
                                ctx.strokeRect(Math.min(a[0], b[0]), Math.min(a[1], b[1]), Math.abs(b[0] - a[0]), Math.abs(b[1] - a[1]))
                            } else if (shape.k === "ellipse") {
                                ctx.ellipse(Math.min(a[0], b[0]), Math.min(a[1], b[1]), Math.abs(b[0] - a[0]), Math.abs(b[1] - a[1]))
                                ctx.stroke()
                            } else if (shape.k === "text") {
                                ctx.font = `${Math.round(shape.w * 6 * s)}px sans-serif`
                                ctx.fillText(shape.t, a[0], a[1])
                            } else if (shape.k === "number") {
                                const r = (shape.w * 3 + 6) * s
                                ctx.ellipse(a[0] - r, a[1] - r, 2 * r, 2 * r)
                                ctx.fill()
                                ctx.fillStyle = "white"
                                ctx.font = `bold ${Math.round(r * 1.2)}px sans-serif`
                                ctx.textAlign = "center"
                                ctx.textBaseline = "middle"
                                ctx.fillText(String(shape.n), a[0], a[1])
                                ctx.textAlign = "start"
                                ctx.textBaseline = "alphabetic"
                            } else if (shape.k === "blur") {
                                ctx.lineWidth = 1
                                ctx.strokeStyle = Qt.alpha("white", 0.6)
                                ctx.strokeRect(Math.min(a[0], b[0]), Math.min(a[1], b[1]), Math.abs(b[0] - a[0]), Math.abs(b[1] - a[1]))
                            }
                        }
                    }
                }

                DragHandler {
                    target: null
                    enabled: editor.mode === "annotate" && !["text", "number"].includes(annotate.tool)
                    cursorShape: Qt.CrossCursor
                    onActiveChanged: {
                        if (active) {
                            annotate.current = { k: annotate.tool, c: annotate.color, w: annotate.lineWidth, p: [annotate.point(centroid.pressPosition)] }
                        } else if (annotate.current) {
                            if (annotate.current.p.length > 1)
                                annotate.add(annotate.current)
                            annotate.current = null
                        }
                    }
                    onCentroidChanged: {
                        if (!active || !annotate.current)
                            return
                        const shape = annotate.current, q = annotate.point(centroid.position)
                        shape.p = shape.k === "pen" ? shape.p.concat([q]) : [shape.p[0], q]
                        annotate.current = Object.assign({}, shape)
                    }
                }
                TapHandler {
                    enabled: editor.mode === "annotate" && ["text", "number"].includes(annotate.tool)
                    onTapped: eventPoint => {
                        const at = annotate.point(eventPoint.position)
                        if (annotate.tool === "number") {
                            const n = annotate.shapes.filter(s => s.k === "number").length + 1
                            annotate.add({ k: "number", c: annotate.color, w: annotate.lineWidth, p: [at], n: n })
                        } else {
                            annotate.commitTyping()
                            annotate.typing = at
                            textField.forceActiveFocus()
                        }
                    }
                }
                TextField {
                    id: textField
                    visible: annotate.typing !== null
                    x: (annotate.typing?.[0] ?? 0) * stage.scale
                    y: (annotate.typing?.[1] ?? 0) * stage.scale - height
                    implicitWidth: 220
                    placeholderText: "Type, then Enter"
                    color: annotate.color
                    font.pixelSize: Math.max(12, annotate.lineWidth * 6 * stage.scale)
                    background: Rectangle { color: Qt.alpha("black", 0.35); radius: 4 }
                    Keys.onReturnPressed: annotate.commitTyping()
                    Keys.onEnterPressed: annotate.commitTyping()
                    Keys.onEscapePressed: { annotate.typing = null; editor.forceActiveFocus() }
                }
            }
        }
    }

    // ---------------------------------------------------------------- mode state

    QtObject {
        id: straighten
        property real angle
        // the zoom that leaves no empty corner: the inverse of the cut straighten_pixels makes
        readonly property real cover: {
            const t = Math.abs(angle) * Math.PI / 180, c = Math.cos(t), s = Math.sin(t), w = edit.width, h = edit.height
            return w > 0 ? 1 / Math.min(w / (w * c + h * s), h / (w * s + h * c)) : 1
        }
    }
    QtObject {
        id: resize
        property int w
        property int h
        property bool locked: true
        function reset() { w = edit.width; h = edit.height }
        function setWidth(value) {
            w = value
            if (locked)
                h = Math.max(1, Math.round(value * edit.height / edit.width))
        }
        function setHeight(value) {
            h = value
            if (locked)
                w = Math.max(1, Math.round(value * edit.width / edit.height))
        }
    }
    QtObject {
        id: adjust
        property real brightness
        property real contrast
        property real saturation
        property real gamma: 1
        function reset() { brightness = 0; contrast = 0; saturation = 0; gamma = 1 }
        function preview() { previewTimer.restart() }
    }
    Timer { // a slider moves fast: the preview catches up once per frame or so
        id: previewTimer
        interval: 16
        onTriggered: if (editor.mode === "adjust") edit.previewAdjust(adjust.brightness, adjust.contrast, adjust.saturation, adjust.gamma)
    }

    // ---------------------------------------------------------------- dialogs

    Dialog {
        id: ask
        property var then
        title: "Unsaved edits"
        anchors.centerIn: parent
        modal: true
        standardButtons: Dialog.Save | Dialog.Discard | Dialog.Cancel
        Label { text: "Save your edits to the picture before leaving?" }
        onAccepted: if (editor.save(editor.path)) Qt.callLater(then)
        onDiscarded: {
            editor.cancel()
            edit.load(editor.path) // back to the file as it is: nothing unsaved left
            close()
            Qt.callLater(then)
        }
        onClosed: editor.forceActiveFocus()
    }

    FileDialog {
        id: saveAs
        fileMode: FileDialog.SaveFile
        nameFilters: ["Pictures (*.png *.jpg *.jpeg *.webp *.avif *.tiff *.bmp)"]
        readonly property string folder: editor.path.slice(0, editor.path.lastIndexOf("/"))
        readonly property string name: editor.path.slice(editor.path.lastIndexOf("/") + 1)
        readonly property string stem: name.includes(".") ? name.slice(0, name.lastIndexOf(".")) : name
        readonly property string suffix: /\.(png|jpe?g|webp|avif|tiff?|bmp)$/i.test(name) ? name.slice(name.lastIndexOf(".")) : ".png"
        currentFolder: "file://" + folder
        selectedFile: "file://" + folder + "/" + stem + " (edited)" + suffix
        onAccepted: {
            editor.save(decodeURIComponent(selectedFile.toString().replace(/^file:\/\//, "")))
            editor.forceActiveFocus()
        }
        onRejected: editor.forceActiveFocus()
    }

    component Tool: ToolButton {
        property string name
        property string tip
        property string label
        icon.name: name
        text: label
        display: label && editor.width > 820 ? AbstractButton.TextBesideIcon : AbstractButton.IconOnly
        focusPolicy: Qt.NoFocus
        ToolTip.visible: hovered
        ToolTip.text: tip
    }
}
