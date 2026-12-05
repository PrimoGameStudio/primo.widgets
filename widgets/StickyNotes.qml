import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.Commons
import qs.Ui
import "StickyNotesModel.js" as Model

// Markdown sticky notes pinned to the desktop. One layer-shell surface per
// configured output, masked to the notes on it, on the Bottom layer under
// normal windows.
//
// Notes live in a hidden file at the plugins root, NOT in config.json.
// Omarchy's shell watches the plugin directory with inotify and reloads every
// plugin on any visible file write; hidden entries in the watch root are
// ignored by PluginRegistry.localPluginIdForPath(), so dragging a note doesn't
// bounce the whole shell. A hidden file *inside* the plugin folder is not
// ignored — the check applies to the first path segment only.
//
// Ported from Omasticky (io.github.huligabuliga.omasticky), MIT, by adapting
// its service/delegate to PrimoWidgets' config-driven host and output filter.
Item {
  id: root

  property var noteSettings: ({})
  property var noteScreens: []
  property string notesPath: ""
  readonly property string notesTmpPath: root.notesPath + ".tmp"

  // Fixed palette cycled by the header dot. Deliberately theme-independent:
  // a sticky note is yellow.
  readonly property var palette: ["#fff4b8", "#d6f5d6", "#fed8e2", "#e7ddf9", "#cfecfb", "#e6e6e6", "#4b4b4b"]
  readonly property bool boardHidden: root.noteSettings.hidden === true
  readonly property bool notesEnabled: root.noteSettings.enabled !== false

  // Notes are mutated in place inside this map; `noteIds` is the only
  // reactive handle, so a keystroke never tears a window down mid-edit.
  property var notes: Object.create(null)
  property var noteIds: []
  property bool loaded: false
  property int seq: 0

  // Bumped when the configured screen set changes, so every surface's
  // Repeater model re-runs and orphans are redrawn somewhere visible.
  property int placement: 0
  property int topStack: 0

  // The plugin owns this file while running, so watching it would reload the
  // notes mid-edit on every write. Manual edits need the shell stopped.
  FileView {
    id: notesFile
    path: root.notesPath
    watchChanges: false
    printErrors: false
    onLoaded: root.load(text())
    // First run: no file yet. Without this the store is never created.
    onLoadFailed: root.load("")
  }

  // FileView's atomicWrites creates a visible "#…" temp file in the plugins
  // root, which Omarchy's inotify watcher reads as a plugin change and reloads
  // the whole shell on every drag. Write a hidden .tmp ourselves, then move it
  // into place — both paths are hidden, so neither event reaches the watcher.
  property string pendingNotesText: ""
  FileView {
    id: notesWriter
    path: root.notesTmpPath
    watchChanges: false
    atomicWrites: false
    printErrors: false
    onSaved: notesMove.running = true
    onSaveFailed: function (error) {
      console.warn("primo.widgets: could not write " + root.notesTmpPath + ": " + error)
    }
  }
  Process {
    id: notesMove
    command: ["mv", "-f", root.notesTmpPath, root.notesPath]
    onExited: function (code) {
      if (code !== 0) console.warn("primo.widgets: could not move notes into place (" + code + ")")
      // A second flush during the move waits here rather than racing it.
      if (root.pendingNotesText !== "") {
        var next = root.pendingNotesText
        root.pendingNotesText = ""
        notesWriter.setText(next)
      }
    }
  }

  function noteData(id) {
    var key = String(id)
    return Object.prototype.hasOwnProperty.call(root.notes, key) ? root.notes[key] : null
  }

  function ink(paper) {
    var c = Qt.color(paper)
    return (0.299 * c.r + 0.587 * c.g + 0.114 * c.b) > 0.55 ? "#1f1f1f" : "#f2f2f2"
  }

  function openLink(url) {
    // A pasted link shouldn't be able to hand xdg-open an arbitrary scheme.
    if (!/^(https?|mailto|file):/i.test(String(url))) return
    Quickshell.execDetached(["xdg-open", String(url)])
  }

  // Same rule as the other widgets: layer shells cannot be scoped by a
  // windowrule, so visibility is decided from the active workspace name.
  function matchesWorkspace(cfg, currentName) {
    if (!cfg) return true
    var want = cfg.workspace
    if (want === undefined || want === null) return true
    want = String(want).trim().toLowerCase()
    if (want === "" || want === "all" || want === "*") return true
    var current = String(currentName === undefined || currentName === null ? "" : currentName).trim().toLowerCase()
    if (current === "") return true
    return want === current
  }

  // ---------------------------------------------------------------- screens
  function screenExists(name) {
    if (!name) return false
    var list = root.noteScreens
    for (var i = 0; i < list.length; i++) if (list[i].name === String(name)) return true
    return false
  }

  function screenFor(name) {
    return Model.screenFor(root.noteScreens, name)
  }

  function focusedScreenName() {
    var monitor = Hyprland.focusedMonitor
    if (monitor && monitor.name) {
      var s = root.screenFor(String(monitor.name))
      return s ? s.name : ""
    }
    var f = root.screenFor("")
    return f ? f.name : ""
  }

  // Notes naming an unplugged or unconfigured output fall to the fallback
  // screen, so changing `outputs` never strands a note nowhere.
  function idsForScreen(scr, placementTick, ids) {
    if (!scr) return []
    var fallback = root.screenFor("")
    var isFallback = fallback && fallback.name === scr.name
    var list = ids || root.noteIds
    var out = []
    for (var i = 0; i < list.length; i++) {
      var note = root.noteData(list[i])
      if (!note) continue
      var name = String(note.screen || "")
      if (name === scr.name) out.push(note.id)
      else if (isFallback && !root.screenExists(name)) out.push(note.id)
    }
    return out
  }

  // ------------------------------------------------------------------- drag
  // A layer surface is clipped to its own output. Once a drag starts the card
  // is grabbed to an image, and every other configured output draws that
  // image at the same layout position: the piece leaving one monitor and the
  // piece arriving on the next meet exactly.
  property string dragId: ""
  property url dragImage: ""
  property int dragGx: 0
  property int dragGy: 0
  property int dragW: 0
  property int dragH: 0
  property var dragGrab: null

  function beginDrag(id, item, w, h) {
    root.dragId = String(id)
    root.dragW = w
    root.dragH = h
    root.dragImage = ""
    root.dragGrab = null
    if (!item || typeof item.grabToImage !== "function") return
    // No target size: left alone the grab is taken at the card's real pixel
    // size, scale included, which renders the crossing half at the wrong
    // resolution on a scaled output.
    item.grabToImage(function (result) {
      if (root.dragId !== String(id) || !result || !result.url) return
      root.dragGrab = result
      root.dragImage = result.url
    })
  }

  function endDrag() {
    root.dragId = ""
    root.dragImage = ""
    root.dragGrab = null
  }

  // ------------------------------------------------------------------ notes
  function addNote(nearId, seed) {
    root.seq += 1
    var id = "n" + root.seq
    var base = nearId ? root.noteData(nearId) : null
    var s = seed || ({})
    root.notes[id] = {
      id: id,
      text: String(s.text || ""),
      x: base ? base.x + 28 : 80,
      y: base ? base.y + 28 : 80,
      w: s.w || (base ? base.w : 260),
      h: s.h || (base ? base.h : 240),
      color: s.color !== undefined ? s.color : (base ? base.color : 0),
      screen: base ? base.screen : root.focusedScreenName()
    }
    root.noteIds = root.noteIds.concat([id])
    root.scheduleSave()
    return id
  }

  readonly property string helpText: [
    "# Cheat sheet",
    "",
    "Click a note to edit its **markdown**, click away to render it.",
    "",
    "- [ ] tick me",
    "- [x] done",
    "",
    "1. numbered lists",
    "2. work too",
    "",
    "`code`, *italic*, **bold**, [links](https://omarchyplugins.com)",
    "",
    "> and quotes",
    "",
    "Header: ● colour · ◀ ▶ move screen · + new · ? help · ✕ delete.",
    "Drag the header to move, the corner grip to resize."
  ].join("\n")

  function addHelpNote() {
    return root.addNote(null, { text: root.helpText, w: 340, h: 380, color: 4 })
  }

  function removeNote(id) {
    var key = String(id)
    if (!root.noteData(key)) return
    delete root.notes[key]
    root.noteIds = root.noteIds.filter(function (n) { return n !== key })
    // An empty desktop has no affordance left to make the next note, so the
    // last delete leaves a fresh blank one behind.
    if (root.noteIds.length === 0 && root.notesEnabled) root.addNote(null)
    else root.scheduleSave()
  }

  // In place on purpose — see the `notes` comment above.
  function updateNote(id, patch) {
    var note = root.noteData(id)
    if (!note) return
    var moved = false
    for (var key in patch) {
      if (key === "screen" && String(note[key]) !== String(patch[key])) moved = true
      note[key] = patch[key]
    }
    // Once the patch is in, never part-way through it. The tick re-runs every
    // surface's model there and then; a model reading the note before the new
    // screen name lands would rebuild the card on the monitor it just left.
    if (moved) root.placement++
    root.scheduleSave()
  }

  function load(raw) {
    // FileView hands us a JSON string; an earlier revision fed it straight
    // into the array loop and made one note per character.
    var list = []
    if (Array.isArray(raw)) list = raw
    else {
      try {
        var parsed = JSON.parse(raw)
        if (Array.isArray(parsed)) list = parsed
      } catch (e) { list = [] }
    }
    root.loaded = true
    var fallback = root.screenFor("")
    var map = Object.create(null)
    var ids = []
    for (var i = 0; i < list.length; i++) {
      var n = list[i] || {}
      var id = String(n.id || ("n" + (i + 1)))
      if (Object.prototype.hasOwnProperty.call(map, id)) continue
      map[id] = {
        id: id,
        text: String(n.text || ""),
        x: Math.max(0, Math.round(Number(n.x) || 0)),
        y: Math.max(0, Math.round(Number(n.y) || 0)),
        w: Math.max(160, Math.round(Number(n.w) || 260)),
        h: Math.max(120, Math.round(Number(n.h) || 240)),
        color: Math.max(0, Math.min(root.palette.length - 1, Math.round(Number(n.color) || 0))),
        screen: String(n.screen || "") || (fallback ? fallback.name : "")
      }
      ids.push(id)
      var num = parseInt(id.replace(/^n/, ""), 10)
      if (isFinite(num) && num > root.seq) root.seq = num
    }
    root.notes = map
    root.noteIds = ids
    if (ids.length === 0 && root.notesEnabled) root.addNote(null)
  }

  function flush() {
    if (!root.loaded) return
    var out = []
    for (var i = 0; i < root.noteIds.length; i++) {
      var n = root.noteData(root.noteIds[i])
      if (!n) continue
      out.push({
        id: n.id, text: n.text, x: n.x, y: n.y,
        w: n.w, h: n.h, color: n.color, screen: n.screen
      })
    }
    var text = JSON.stringify(out) + "\n"
    if (notesMove.running) {
      root.pendingNotesText = text
      return
    }
    notesWriter.setText(text)
  }

  Timer {
    id: saveTimer
    interval: 400
    onTriggered: root.flush()
  }

  function scheduleSave() { saveTimer.restart() }

  // The debounce leaves up to 400ms of edits in memory only; commit on exit.
  Component.onDestruction: root.flush()

  // FileView reports its real state asynchronously; a deferred reload covers
  // both an existing store and the onLoadFailed first-run path above.
  Component.onCompleted: Qt.callLater(function () { notesFile.reload() })
  onNoteScreensChanged: root.placement++

  // --------------------------------------------------------------- windows
  Variants {
    model: root.noteScreens

    PanelWindow {
      id: surface
      required property var modelData

      readonly property var noteIds: root.idsForScreen(surface.modelData, root.placement, root.noteIds)

      // Cards register themselves so the input mask follows them. Only changes
      // when a note is added, removed, or handed to another screen.
      property var cards: []
      function addCard(item) {
        var next = surface.cards.slice()
        next.push(item)
        surface.cards = next
      }
      function dropCard(item) {
        surface.cards = surface.cards.filter(function (c) { return c !== item })
      }

      screen: modelData

      // Workspace tracking, per output, same shape as the widget surface.
      property string activeWorkspace: ""
      readonly property string liveWorkspaceName: {
        var values = Hyprland.workspaces.values
        var mine = String(modelData.name)
        for (var i = 0; i < values.length; i++) {
          var w = values[i]
          if (w && w.active && w.monitor && String(w.monitor.name) === mine) return String(w.name)
        }
        return ""
      }
      function syncWorkspace() { surface.activeWorkspace = surface.liveWorkspaceName }
      Timer {
        id: wsTimer
        interval: 120
        repeat: true
        onTriggered: surface.syncWorkspace()
      }
      Connections {
        target: Hyprland.workspaces
        function onValuesChanged() { wsTimer.restart() }
      }
      Component.onCompleted: {
        Hyprland.refreshWorkspaces()
        wsTimer.restart()
      }

      readonly property bool workspaceMatch: root.matchesWorkspace(root.noteSettings, surface.activeWorkspace)
      visible: root.notesEnabled && !root.boardHidden && surface.workspaceMatch
      color: "transparent"
      anchors { top: true; bottom: true; left: true; right: true }
      updatesEnabled: true

      // ScreenMoveRemap was removed in Quickshell 0.3.2 / Omarchy 4.6.
      // Without it, notes won't auto-reposition when a monitor is rearranged
      // until the shell restarts — acceptable degradation, and it keeps the
      // whole widget plugin (and every other widget) from failing to load.

      // exclusiveZone 0 reserves nothing, but still respects the bar's own
      // zone, so the surface starts below the bar instead of behind it.
      exclusionMode: ExclusionMode.Normal
      exclusiveZone: 0

      WlrLayershell.namespace: "primo.widgets.notes"
      WlrLayershell.layer: root.noteSettings.alwaysOnTop === true ? WlrLayer.Top : WlrLayer.Bottom
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand

      // One mask rect per note, so a desktop-sized surface only swallows
      // clicks that land on an actual note.
      Instantiator {
        id: maskParts
        model: surface.cards
        delegate: Region {
          required property var modelData
          x: modelData.x
          y: modelData.y
          width: modelData.width
          height: modelData.height
        }
        onObjectAdded: surface.rebuildMask()
        onObjectRemoved: surface.rebuildMask()
      }
      property var maskRegions: []
      function rebuildMask() {
        var parts = []
        for (var i = 0; i < maskParts.count; i++) parts.push(maskParts.objectAt(i))
        surface.maskRegions = parts
      }
      mask: Region { regions: surface.maskRegions }

      // The half of a crossing note that has left its own screen. Outside
      // `cards`, so it adds nothing to the input mask: that pointer is already
      // grabbed by the surface the note came from.
      Image {
        visible: root.dragId !== "" && surface.noteIds.indexOf(root.dragId) === -1
        source: root.dragImage
        cache: false
        x: root.dragGx - (surface.screen ? surface.screen.x : 0)
        y: root.dragGy - (surface.screen ? surface.screen.y : 0)
        width: root.dragW
        height: root.dragH
        z: root.topStack + 1
      }

      Repeater {
        model: surface.noteIds

        Item {
          id: win
          required property var modelData
          anchors.fill: parent
          z: win.stack

          property int stack: 0
          function raise() { win.stack = ++root.topStack }

          readonly property var note: root.noteData(win.modelData)
          property int nx: 80
          property int ny: 80
          property int nw: 260
          property int nh: 240
          property int ci: 0
          property bool armedForDelete: false
          property string nscreen: ""

          property int pointerGx: 0
          property int pointerGy: 0
          function trackPointer(mx, my) {
            win.pointerGx = (surface.screen ? surface.screen.x : 0) + win.nx + mx
            win.pointerGy = (surface.screen ? surface.screen.y : 0) + win.ny + my
          }
          function dragTo(lx, ly) {
            var sx = surface.screen ? surface.screen.x : 0
            var sy = surface.screen ? surface.screen.y : 0
            var b = Model.bounds(root.noteScreens)
            var insetW = surface.screen ? surface.screen.width - win.width : 0
            var insetH = surface.screen ? surface.screen.height - win.height : 0
            win.nx = Math.max(b.x1, Math.min(lx + sx, b.x2 - insetW - win.nw)) - sx
            win.ny = Math.max(b.y1, Math.min(ly + sy, b.y2 - insetH - win.nh)) - sy
          }
          function publishDrag() {
            root.dragGx = (surface.screen ? surface.screen.x : 0) + win.nx
            root.dragGy = (surface.screen ? surface.screen.y : 0) + win.ny
          }
          function settle() {
            root.endDrag()
            var from = surface.screen
            if (!from) return
            var insetW = from.width - win.width
            var insetH = from.height - win.height
            var to = Model.screenForDrop(root.noteScreens, win.pointerGx, win.pointerGy, insetW, insetH) || from
            var placed = Model.relocate(win.nx, win.ny, win.nw, win.nh,
              { x: from.x, y: from.y },
              { x: to.x, y: to.y, usableW: to.width - insetW, usableH: to.height - insetH })
            // Position first, screen last: handing the note over tears this
            // delegate down and rebuilds it from what is stored at that moment.
            win.nx = placed.x
            win.ny = placed.y
            if (to.name !== from.name) win.nscreen = to.name
          }

          readonly property var leftScreen: Model.adjacentScreen(root.noteScreens, surface.screen, -1)
          readonly property var rightScreen: Model.adjacentScreen(root.noteScreens, surface.screen, 1)
          function moveToScreen(to) {
            var from = surface.screen
            if (!from || !to) return
            var placed = Model.clampOnto(win.nx, win.ny, win.nw, win.nh,
              to.width - (from.width - win.width),
              to.height - (from.height - win.height))
            win.nx = placed.x
            win.ny = placed.y
            win.nscreen = to.name
          }

          property string source: ""
          property bool editing: false
          function followLink(link) {
            var s = String(link)
            if (s.indexOf("toggle:") !== 0) {
              root.openLink(s)
              return
            }
            var next = Model.toggleTask(win.source, parseInt(s.slice(7), 10))
            if (next === win.source) return
            win.source = next
            body.text = next
            root.updateNote(win.modelData, { text: next })
          }

          readonly property color paper: root.palette[Math.min(ci, root.palette.length - 1)]
          readonly property color pen: root.ink(paper)
          readonly property bool dark: pen === Qt.color("#f2f2f2")
          readonly property color headerPaper: dark ? Qt.lighter(paper, 1.4) : Qt.darker(paper, 1.07)
          function clampX(v) { return Math.max(0, Math.min(v, Math.max(0, win.width - win.nw))) }
          function clampY(v) { return Math.max(0, Math.min(v, Math.max(0, win.height - win.nh))) }

          Component.onCompleted: {
            surface.addCard(card)
            if (!note) return
            nx = note.x
            ny = note.y
            nw = note.w
            nh = note.h
            ci = note.color
            nscreen = note.screen
            win.source = note.text
            body.text = note.text
          }
          // A card can go away mid-drag (output list change). The ghost is
          // outside the mask, so nothing else would ever clear it.
          Component.onDestruction: {
            if (root.dragId === win.modelData) root.endDrag()
            surface.dropCard(card)
          }
          onEditingChanged: if (editing) body.forceActiveFocus()
          onNxChanged: root.updateNote(win.modelData, { x: nx })
          onNyChanged: root.updateNote(win.modelData, { y: ny })
          onNwChanged: root.updateNote(win.modelData, { w: nw })
          onNhChanged: root.updateNote(win.modelData, { h: nh })
          onCiChanged: root.updateNote(win.modelData, { color: ci })
          onNscreenChanged: root.updateNote(win.modelData, { screen: nscreen })

          // Notes saved on a wider monitor can restore outside the surface:
          // undrawn, unclickable, recoverable only by editing the config.
          function rescueOffscreen() {
            if (win.width <= 0 || win.height <= 0) return
            if (win.nx + win.nw > 0 && win.ny + win.nh > 0
              && win.nx < win.width && win.ny < win.height) return
            win.nx = win.clampX(win.nx)
            win.ny = win.clampY(win.ny)
          }
          onWidthChanged: win.rescueOffscreen()
          onHeightChanged: win.rescueOffscreen()

          Rectangle {
            id: card
            x: win.nx
            y: win.ny
            width: win.nw
            height: win.nh
            color: win.paper
            radius: Style.cornerRadius
            border.width: 1
            border.color: win.dark ? Qt.lighter(win.paper, 1.6) : Qt.darker(win.paper, 1.25)

            // ------------------------------------------------------- header
            Rectangle {
              id: header
              anchors { top: parent.top; left: parent.left; right: parent.right }
              height: 24
              radius: Style.cornerRadius
              color: win.headerPaper

              Rectangle {
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                height: Math.max(1, Style.cornerRadius)
                color: parent.color
              }

              MouseArea {
                id: dragArea
                anchors.fill: parent
                cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                property real ox: 0
                property real oy: 0
                onPressed: function (m) { ox = m.x; oy = m.y; win.raise(); win.trackPointer(m.x, m.y) }
                onPositionChanged: function (m) {
                  if (!pressed) return
                  win.trackPointer(m.x, m.y)
                  win.dragTo(Math.round(win.nx + m.x - ox), Math.round(win.ny + m.y - oy))
                  if (root.dragId !== win.modelData) root.beginDrag(win.modelData, card, win.nw, win.nh)
                  win.publishDrag()
                }
                onReleased: win.settle()
                onCanceled: win.settle()
              }

              Row {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter; rightMargin: 4 }
                spacing: 2

                component HeaderButton: Rectangle {
                  property alias glyph: label.text
                  property color glyphColor: win.pen
                  signal activated
                  width: 20
                  height: 20
                  radius: 3
                  color: hover.containsMouse ? Qt.rgba(win.pen.r, win.pen.g, win.pen.b, 0.12) : "transparent"
                  Text {
                    id: label
                    anchors.centerIn: parent
                    color: parent.glyphColor
                    font.family: Style.font.family
                    font.pixelSize: Style.font.body
                  }
                  MouseArea {
                    id: hover
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: parent.activated()
                  }
                }

                HeaderButton {
                  glyph: "●"
                  glyphColor: win.dark ? "#f2f2f2" : Qt.darker(win.paper, 1.9)
                  onActivated: win.ci = (win.ci + 1) % root.palette.length
                }
                HeaderButton {
                  glyph: "◀"
                  visible: !!win.leftScreen
                  onActivated: win.moveToScreen(win.leftScreen)
                }
                HeaderButton {
                  glyph: "▶"
                  visible: !!win.rightScreen
                  onActivated: win.moveToScreen(win.rightScreen)
                }
                HeaderButton {
                  glyph: "+"
                  onActivated: root.addNote(win.modelData)
                }
                HeaderButton {
                  glyph: "?"
                  onActivated: root.addHelpNote()
                }
                HeaderButton {
                  glyph: win.armedForDelete ? "✕?" : "✕"
                  glyphColor: win.armedForDelete ? "#c0392b" : win.pen
                  // A note with text costs a confirmation; an empty one doesn't.
                  onActivated: {
                    if (win.source.length === 0 || win.armedForDelete) root.removeNote(win.modelData)
                    else { win.armedForDelete = true; disarm.restart() }
                  }
                }
              }

              Timer {
                id: disarm
                interval: 3000
                onTriggered: win.armedForDelete = false
              }
            }

            // --------------------------------------------------------- body
            Flickable {
              id: flick
              anchors {
                top: header.bottom
                left: parent.left
                right: parent.right
                bottom: parent.bottom
                margins: 10
              }
              clip: true
              contentWidth: width
              contentHeight: win.editing ? body.implicitHeight : Math.max(rendered.implicitHeight, 20)
              interactive: contentHeight > height
              boundsBehavior: Flickable.StopAtBounds

              function ensureVisible(r) {
                if (contentY >= r.y) contentY = r.y
                else if (contentY + height <= r.y + r.height) contentY = r.y + r.height - height
              }

              Text {
                id: rendered
                visible: !win.editing
                width: flick.width
                wrapMode: Text.Wrap
                textFormat: Text.MarkdownText
                text: win.editing ? "" : Model.renderMarkdown(win.source)
                color: win.pen
                linkColor: win.dark ? "#8ab4f8" : "#12489c"
                font.family: Style.font.family
                font.pixelSize: Style.font.subtitle
              }

              // Own link hit-testing rather than trusting which presses a Text
              // accepts; also switches to the editor on a plain click.
              MouseArea {
                width: flick.width
                height: Math.max(flick.height, flick.contentHeight)
                visible: !win.editing
                hoverEnabled: true
                cursorShape: rendered.linkAt(mouseX, mouseY) ? Qt.PointingHandCursor : Qt.IBeamCursor
                onClicked: function (m) {
                  win.raise()
                  var link = rendered.linkAt(m.x, m.y)
                  if (link) win.followLink(link)
                  else win.editing = true
                }
              }

              Text {
                visible: !win.editing && win.source.length === 0
                text: "Take a note…"
                color: Qt.rgba(win.pen.r, win.pen.g, win.pen.b, 0.4)
                font.family: Style.font.family
                font.pixelSize: Style.font.subtitle
              }

              TextEdit {
                id: body
                visible: win.editing
                width: flick.width
                wrapMode: TextEdit.Wrap
                selectByMouse: true
                persistentSelection: true
                color: win.pen
                selectionColor: Qt.rgba(win.pen.r, win.pen.g, win.pen.b, 0.25)
                selectedTextColor: win.pen
                font.family: Style.font.family
                font.pixelSize: Style.font.subtitle
                onTextChanged: {
                  win.source = text
                  root.updateNote(win.modelData, { text: text })
                }
                onCursorRectangleChanged: if (win.editing) flick.ensureVisible(cursorRectangle)
                onActiveFocusChanged: if (!activeFocus) win.editing = false
                Keys.onEscapePressed: win.editing = false
              }
            }

            // --------------------------------------------------- resize grip
            MouseArea {
              anchors { right: parent.right; bottom: parent.bottom }
              width: 16
              height: 16
              cursorShape: Qt.SizeFDiagCursor
              property real ox: 0
              property real oy: 0
              onPressed: function (m) { ox = m.x; oy = m.y }
              onPositionChanged: function (m) {
                if (!pressed) return
                win.nw = Math.max(180, Math.min(win.width - win.nx, Math.round(win.nw + m.x - ox)))
                win.nh = Math.max(120, Math.min(win.height - win.ny, Math.round(win.nh + m.y - oy)))
              }

              Repeater {
                model: [4, 8, 12]
                Rectangle {
                  required property int modelData
                  width: modelData * 1.1
                  height: 1
                  color: Qt.rgba(win.pen.r, win.pen.g, win.pen.b, 0.35)
                  x: parent.width - 1 - width / 2 - modelData / 2
                  y: parent.height - 1 - modelData / 2
                  rotation: -45
                }
              }
            }
          }
        }
      }
    }
  }
}
