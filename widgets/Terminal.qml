import QtQuick
import Primo.Terminal

// Terminal widget - an interactive terminal emulator on the desktop layer.
// Backed by a C++ QML plugin (Primo.Terminal.TerminalItem) that owns a PTY,
// runs the user's shell, and renders the terminal state via libghostty-vt.
// Displayed on the Bottom layer with click-to-focus input; keystrokes are
// only delivered to the terminal when it has focus.
Item {
  id: root

  property var widgetSettings: ({})
  property color themeColor: "#ffffff"
  property var themePalette: []
  property bool workspaceVisible: true

  signal focusRequested()

  // Keyboard shortcuts: Esc hides the find bar / clears search.
  // Ctrl+F is intercepted in C++ (keyPressEvent) and emitted as findRequested().
  Keys.enabled: true
  Keys.onPressed: {
    if (event.key === Qt.Key_Escape && root.findVisible) {
      event.accepted = true
      root.findVisible = false
      terminal.clearSearch()
    }
  }

  readonly property bool enabled: widgetSettings.enabled === true
  readonly property real xRatio: (typeof widgetSettings.xRatio === "number") ? widgetSettings.xRatio : 0.5
  readonly property real yRatio: (typeof widgetSettings.yRatio === "number") ? widgetSettings.yRatio : 0.5
  readonly property int widgetWidth: Math.max(200, Math.round(Number(widgetSettings.width) || 800))
  readonly property int widgetHeight: Math.max(100, Math.round(Number(widgetSettings.height) || 400))
  readonly property real opacityVal: (typeof widgetSettings.opacity === "number") ? widgetSettings.opacity : 0.9
  readonly property string shell: widgetSettings.shell ? String(widgetSettings.shell) : ""
  readonly property string fontFamily: widgetSettings.fontFamily ? String(widgetSettings.fontFamily) : "monospace"
  readonly property real fontSize: (typeof widgetSettings.fontSize === "number") ? widgetSettings.fontSize : 14
  readonly property real lineHeight: (typeof widgetSettings.lineHeight === "number") ? widgetSettings.lineHeight : 1.0
  readonly property int padding: Math.max(0, Math.round(Number(widgetSettings.padding) || 8))
  readonly property bool cursorBlink: widgetSettings.cursorBlink !== false
  readonly property int cursorStyle: {
    var v = String(widgetSettings.cursorStyle || "").toLowerCase()
    if (v === "bar") return 0
    if (v === "block") return 1
    if (v === "underline") return 2
    if (v === "hollow") return 3
    return -1 // follow the terminal's DECSCUSR
  }
  readonly property bool showTitle: widgetSettings.showTitle === true

  // Copy toast: shown briefly when text is copied to the clipboard.
  property bool copyToastVisible: false
  property string copyToastText: "Copied"

  // Find-in-terminal overlay.
  property bool findVisible: false
  property string findText: ""

  // Height reserved at the top of the pane for the optional OSC-title header,
  // so terminal rendering never overlaps it.
  readonly property real titleHeight: ((root.showTitle && terminal && terminal.title.length > 0)
    ? Math.max(9, root.fontSize - 3) + 6
    : 0)

  width: widgetWidth
  height: widgetHeight
  x: parent ? Math.round(parent.width * root.xRatio - width / 2) : 0
  y: parent ? Math.round(parent.height * root.yRatio - height / 2) : 0
  // No `visible:` binding here on purpose: Service.qml owns visibility so it
  // can AND in the per-workspace gate.
  // Opacity is applied once, on TerminalItem (see below); do not set it here
  // or it would compound with TerminalItem's own opacity.

  TerminalItem {
    id: terminal

    anchors.fill: parent
    enabled: root.enabled && root.workspaceVisible
    shell: root.shell
    fontFamily: root.fontFamily
    fontSize: root.fontSize
    foreground: root.themePalette.length > 1 ? root.themePalette[1] : root.themeColor
    background: root.themePalette.length > 0 ? root.themePalette[0] : "#1e1e2e"
    opacity: root.opacityVal
    titleHeight: root.titleHeight
    lineHeight: root.lineHeight
    padding: root.padding
    cursorStyle: root.cursorStyle
    cursorBlink: root.cursorBlink

    // Focus follows the workspace-visible state; clicking the pane focuses it.
    focus: root.enabled && root.workspaceVisible

    // Key events are handled by TerminalItem::keyPressEvent/keyReleaseEvent in
    // C++ so the real character text (needed by libghostty-vt's encoder) is
    // preserved; a QML Keys handler would also duplicate each event.

    // Mouse: press/release/drag/wheel are forwarded to the C++ item, which
    // handles local text selection when the app hasn't enabled mouse tracking.
    MouseArea {
      id: mouse
      anchors.fill: parent
      hoverEnabled: true
      enabled: root.enabled && root.workspaceVisible
      acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
      property int mods: (mouse.modifiers & Qt.ShiftModifier ? 1 : 0)
        | (mouse.modifiers & Qt.ControlModifier ? 2 : 0)
        | (mouse.modifiers & Qt.AltModifier ? 4 : 0)
        | (mouse.modifiers & Qt.MetaModifier ? 8 : 0)
      onPressed: terminal.mousePress(mouse.x, mouse.y, mouse.button, mods)
      onReleased: terminal.mouseRelease(mouse.x, mouse.y, mouse.button, mods)
      onPositionChanged: {
        if (mouse.buttons !== Qt.NoButton)
          terminal.mouseMove(mouse.x, mouse.y, mouse.buttons, mods)
      }
      onWheel: terminal.mouseWheel(mouse.x, mouse.y, wheel.angleDeltaX, wheel.angleDeltaY)
      onClicked: {
        terminal.focusIn()
        root.focusRequested()
      }
    }

    // Focus affordance: a thin accent border when the pane owns the keyboard.
    Rectangle {
      anchors.fill: parent
      color: "transparent"
      border.width: terminal.focused ? 2 : 0
      border.color: root.themePalette.length > 2 ? root.themePalette[2] : root.themeColor
      opacity: 0.75
      visible: terminal.focused
    }

    // Optional title bar from the shell's OSC title sequences.
    Text {
      visible: root.showTitle && terminal.title.length > 0
      anchors.left: parent.left
      anchors.leftMargin: root.padding + 4
      anchors.top: parent.top
      anchors.topMargin: 2
      text: terminal.title
      color: root.themePalette.length > 1 ? root.themePalette[1] : root.themeColor
      opacity: 0.7
      font.family: root.fontFamily
      font.pixelSize: Math.max(9, root.fontSize - 3)
      elide: Text.ElideRight
      width: parent.width - 2 * (root.padding + 4)
    }

    // Surface backend errors instead of silently painting a blank panel.
    Text {
      anchors.centerIn: parent
      visible: terminal.lastError.length > 0
      text: terminal.lastError
      color: terminal.foreground
      font.family: root.fontFamily
      font.pixelSize: Math.max(10, root.fontSize)
      wrapMode: Text.Wrap
      horizontalAlignment: Text.AlignHCenter
    }

    // Shell exited: offer a one-click restart.
    Rectangle {
      anchors.centerIn: parent
      visible: terminal.enabled && !terminal.processRunning && terminal.lastError.length === 0
      width: Math.min(parent.width - 40, 320)
      height: 96
      radius: 8
      color: root.themePalette.length > 0 ? root.themePalette[0] : "#1e1e2e"
      border.width: 1
      border.color: root.themePalette.length > 1 ? root.themePalette[1] : root.themeColor

      Column {
        anchors.centerIn: parent
        spacing: 8
        Text {
          anchors.horizontalCenter: parent.horizontalCenter
          text: terminal.exitCode >= 0
            ? "Shell exited (code " + terminal.exitCode + ")"
            : terminal.exitCode < 0
              ? "Shell terminated (signal " + (-terminal.exitCode) + ")"
              : "Shell exited"
          color: root.themePalette.length > 1 ? root.themePalette[1] : root.themeColor
          font.family: root.fontFamily
          font.pixelSize: Math.max(11, root.fontSize)
        }
        Row {
          anchors.horizontalCenter: parent.horizontalCenter
          spacing: 12
          Rectangle {
            width: 90
            height: 30
            radius: 5
            color: root.themePalette.length > 2 ? root.themePalette[2] : root.themeColor
            Text {
              anchors.centerIn: parent
              text: "Restart"
              color: root.themePalette.length > 0 ? root.themePalette[0] : "#1e1e2e"
              font.family: root.fontFamily
              font.pixelSize: Math.max(10, root.fontSize - 2)
            }
            MouseArea {
              anchors.fill: parent
              onClicked: {
                terminal.restart()
                root.focusRequested()
              }
            }
          }
          Rectangle {
            width: 90
            height: 30
            radius: 5
            color: root.themePalette.length > 2 ? root.themePalette[2] : root.themeColor
            Text {
              anchors.centerIn: parent
              text: "Reset"
              color: root.themePalette.length > 0 ? root.themePalette[0] : "#1e1e2e"
              font.family: root.fontFamily
              font.pixelSize: Math.max(10, root.fontSize - 2)
            }
            MouseArea {
              anchors.fill: parent
              onClicked: {
                terminal.reset()
                root.focusRequested()
              }
            }
          }
        }
      }
    }

    // Copy toast - brief confirmation when text is copied.
    Rectangle {
      id: copyToast
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: parent.top
      anchors.topMargin: 10
      visible: root.copyToastVisible
      width: 200
      height: 30
      radius: 6
      color: "#000000"
      opacity: 0.8
      Behavior on opacity { NumberAnimation { duration: 150 } }

      Text {
        anchors.centerIn: parent
        text: root.copyToastText
        color: "#ffffff"
        font.family: root.fontFamily
        font.pixelSize: Math.max(10, root.fontSize - 2)
        wrapMode: Text.WordWrap
      }
    }

    // New-output indicator: shown when scrolled up and new output has arrived.
    // Clicking it jumps back to the bottom.
    Rectangle {
      id: newOutputIndicator
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      anchors.rightMargin: 10
      anchors.bottomMargin: 10
      visible: terminal.newOutputPending && terminal.scrollOffset > 0
      width: 100
      height: 30
      radius: 6
      color: "#000000"
      opacity: 0.75
      Behavior on opacity { NumberAnimation { duration: 150 } }

      Column {
        anchors.centerIn: parent
        spacing: 2
        Text {
          text: "New output"
          color: "#ffffff"
          font.family: root.fontFamily
          font.pixelSize: Math.max(9, root.fontSize - 3)
        }
        Text {
          text: "↓ to bottom"
          color: root.themePalette.length > 2 ? root.themePalette[2] : root.themeColor
          font.family: root.fontFamily
          font.pixelSize: Math.max(8, root.fontSize - 4)
        }
      }

      MouseArea {
        anchors.fill: parent
        onClicked: {
          terminal.scrollToBottom()
          root.focusRequested()
        }
      }
    }

    // Scrollbar on the right edge, only when there is scrollback.
    Rectangle {
      id: scrollbar
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      width: 10
      visible: terminal.scrollMax > 0
      color: "transparent"

      // Track
      Rectangle {
        anchors.fill: parent
        color: "#2a2a3e"
        opacity: 0.35
        radius: 4
        anchors.margins: 2
        anchors.rightMargin: 2
        anchors.leftMargin: 2
        anchors.topMargin: 2
        anchors.bottomMargin: 2
      }

      // Thumb - draggable, size reflects visible fraction of scrollback.
      Rectangle {
        id: scrollThumb
        width: 8
        height: Math.max(24, parent.height * terminal.rows / Math.max(1, terminal.rows + terminal.scrollMax))
        anchors.right: parent.right
        anchors.rightMargin: 2
        color: root.themePalette.length > 2 ? root.themePalette[2] : root.themeColor
        opacity: 0.6
        radius: 4
        y: terminal.scrollMax > 0 && parent.height > 0
          ? (terminal.scrollOffset / terminal.scrollMax) * (parent.height - height)
          : 0

        MouseArea {
          id: scrollDrag
          anchors.fill: parent
          hoverEnabled: true
          acceptedButtons: Qt.LeftButton
          property real startY: 0
          property int startOffset: 0
          onPressed: {
            startY = mouse.y
            startOffset = terminal.scrollOffset
          }
          onPositionChanged: {
            if (mouse.buttons & Qt.LeftButton && parent.height > scrollThumb.height) {
              const dragDelta = mouse.y - startY
              const scrollChange = (dragDelta / (parent.height - scrollThumb.height)) * terminal.scrollMax
              terminal.scrollViewport(Math.round(scrollChange))
              startY = mouse.y
            }
          }
          onEntered: scrollThumb.opacity = 0.8
          onExited: scrollThumb.opacity = 0.6
        }
      }

      // Click the track (left button only) to jump to that position.
      MouseArea {
        anchors.fill: parent
        enabled: terminal.scrollMax > 0
        acceptedButtons: Qt.LeftButton
        onPressed: {
          if (!scrollDrag.contains(mouse.x, mouse.y) && parent.height > scrollThumb.height) {
            const frac = (mouse.y - 2) / Math.max(1, parent.height - 4)
            const target = Math.round(frac * terminal.scrollMax)
            terminal.scrollViewport(terminal.scrollOffset - target)
            scrollThumb.y = Math.max(0, Math.min(parent.height - scrollThumb.height, mouse.y - scrollThumb.height / 2))
          }
        }
      }
    }

    onCopied: {
      root.copyToastText = text.length > 40 ? text.slice(0, 40) + "…" : text
      root.copyToastVisible = true
      root.copyToastTimer.restart()
    }

    onSearchChanged: {
      root.findText = terminal.searchActive ? root.findText : ""
    }

    onFindRequested: {
      root.findVisible = true
      findInput.focus = true
    }
  }

// Find bar overlay - appears on Ctrl+F, Esc to hide.
Rectangle {
  id: findBar
  anchors.horizontalCenter: parent.horizontalCenter
  anchors.top: parent.top
  anchors.topMargin: 10
  visible: root.findVisible
  width: 320
  height: 30
  radius: 6
  color: "#000000"
  opacity: 0.85
  Behavior on opacity { NumberAnimation { duration: 150 } }

  Row {
    anchors.centerIn: parent
    spacing: 6

    TextInput {
      id: findInput
      width: 200
      height: 24
      text: root.findText
      font.family: root.fontFamily
      font.pixelSize: Math.max(10, root.fontSize - 2)
      color: "#ffffff"
      onTextChanged: {
        root.findText = text
        terminal.setSearchNeedle(text)
      }
      Keys.onReturnPressed: terminal.setSearchNeedle(text)
      Keys.onPressed: {
        if (event.key === Qt.Key_Escape) {
          event.accepted = true
          root.findVisible = false
          terminal.clearSearch()
        }
      }
    }

    // Next match button
    Rectangle {
      id: findNext
      width: 30
      height: 24
      radius: 4
      color: terminal.searchActive ? (root.themePalette.length > 2 ? root.themePalette[2] : root.themeColor) : "#444444"
      opacity: terminal.searchActive ? 0.8 : 0.4
      Text {
        anchors.centerIn: parent
        text: "▼"
        color: "#000000"
        font.pixelSize: 12
      }
      MouseArea {
        anchors.fill: parent
        enabled: terminal.searchActive
        onClicked: terminal.searchNext()
      }
    }

    // Previous match button
    Rectangle {
      id: findPrev
      width: 30
      height: 24
      radius: 4
      color: terminal.searchActive ? (root.themePalette.length > 2 ? root.themePalette[2] : root.themeColor) : "#444444"
      opacity: terminal.searchActive ? 0.8 : 0.4
      Text {
        anchors.centerIn: parent
        text: "▲"
        color: "#000000"
        font.pixelSize: 12
      }
      MouseArea {
        anchors.fill: parent
        enabled: terminal.searchActive
        onClicked: terminal.searchPrev()
      }
    }

    Text {
      text: terminal.searchActive
        ? (terminal.searchSelectedIndex + 1) + " of " + terminal.searchTotalMatches
        : ""
      color: root.themePalette.length > 2 ? root.themePalette[2] : root.themeColor
      font.family: root.fontFamily
      font.pixelSize: Math.max(9, root.fontSize - 3)
      opacity: 0.8
    }
  }
}

// Hide the copy toast after a short delay.
Timer {
  id: copyToastTimer
  interval: 1500
  repeat: false
  onTriggered: root.copyToastVisible = false
}
}
