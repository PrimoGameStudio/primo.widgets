import QtQuick
import Primo.Terminal

// TerminalPane - a single terminal pane (PTY + rendering) with its own settings.
// Each pane is independent: its own shell, font, cursor, etc.
// The parent layout is responsible for positioning and focus management.
Item {
  id: root

  property var settings: ({})
  property color themeColor: "#ffffff"
  property var themePalette: []
  property bool workspaceVisible: true
  // Hidden panes keep their PTY alive but stop rendering and accepting input.
  property bool suspended: false
  property real opacityVal: 1.0
  property bool exitClearsScreen: true
  property bool showCloseButton: false

  readonly property alias terminalItem: terminal

  signal focusRequested(var pane)
  signal titleChanged(string title)
  signal findRequested()
  signal newTabRequested()
  signal splitRequested(string direction)
  signal closeRequested()

  // Use the inherited QQuickItem opacity (TerminalItem no longer shadows it).
  opacity: root.opacityVal

  // Writable so the parent layout can disable PTYs when the widget is off.
  property bool enabled: settings.enabled === true
  readonly property string shell: settings.shell ? String(settings.shell) : ""
  readonly property string fontFamily: settings.fontFamily ? String(settings.fontFamily) : "monospace"
  readonly property real fontSize: (typeof settings.fontSize === "number") ? settings.fontSize : 14
  readonly property real lineHeight: (typeof settings.lineHeight === "number") ? settings.lineHeight : 1.0
  readonly property int padding: Math.max(0, Math.round(Number(settings.padding) || 8))
  readonly property bool cursorBlink: settings.cursorBlink !== false
  readonly property int cursorStyle: {
    var v = String(settings.cursorStyle || "").toLowerCase()
    if (v === "bar") return 0
    if (v === "block") return 1
    if (v === "underline") return 2
    if (v === "hollow") return 3
    return -1 // follow the terminal's DECSCUSR
  }

  function refocus() {
    if (!root.suspended && root.enabled) terminal.forceActiveFocus()
  }

  TerminalItem {
    id: terminal

    anchors.fill: parent
    enabled: root.enabled
    suspended: root.suspended
    shell: root.shell
    fontFamily: root.fontFamily
    fontSize: root.fontSize
    foreground: root.themePalette.length > 1 ? root.themePalette[1] : root.themeColor
    background: root.themePalette.length > 0 ? root.themePalette[0] : "#1e1e2e"
    lineHeight: root.lineHeight
    padding: root.padding
    cursorStyle: root.cursorStyle
    cursorBlink: root.cursorBlink
    exitClearsScreen: root.exitClearsScreen

    focus: root.enabled && !root.suspended

    Component.onCompleted: root.refocus()
    onSuspendedChanged: if (!root.suspended) root.refocus()

    // Track focus wherever it comes from (click, forceActiveFocus, Tab, ...).
    onFocusedChanged: {
      if (terminal.focused) root.focusRequested(terminal)
    }

    onFindRequested: root.findRequested()
    onTitleChanged: root.titleChanged(terminal.title)
    onNewTabRequested: root.newTabRequested()
    onSplitRequested: root.splitRequested(direction)
    onClosePaneRequested: root.closeRequested()

    // Key events are handled by TerminalItem::keyPressEvent/keyReleaseEvent in C++.
    MouseArea {
      id: mouse
      anchors.fill: parent
      hoverEnabled: true
      enabled: root.enabled && !root.suspended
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
        root.focusRequested(terminal)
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
      visible: terminal.enabled && !terminal.processRunning && terminal.lastError.length === 0 && !root.suspended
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
                root.focusRequested(terminal)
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
                root.focusRequested(terminal)
              }
            }
          }
        }
      }
    }

    // Scrollbar: drag the thumb or click the track to jump through scrollback.
    Rectangle {
      id: scrollbar
      anchors.top: parent.top
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      width: 8
      color: "#000000"
      opacity: 0.35
      visible: terminal.scrollMax > 0 && !root.suspended

      function thumbHeight() {
        return Math.max(16, height * terminal.rows / Math.max(1, terminal.rows + terminal.scrollMax))
      }
      function jumpTo(my) {
        var usable = Math.max(1, height - thumbHeight())
        var pos = (my - thumbHeight() / 2) / usable
        pos = Math.max(0, Math.min(1, pos))
        terminal.scrollToOffset(Math.round(pos * terminal.scrollMax))
      }

      MouseArea {
        anchors.fill: parent
        onPressed: scrollbar.jumpTo(mouse.y)
        onPositionChanged: if (pressed) scrollbar.jumpTo(mouse.y)
      }

      Rectangle {
        x: 1
        width: parent.width - 2
        height: scrollbar.thumbHeight()
        y: (parent.height - height) * (terminal.scrollMax > 0 ? terminal.scrollOffset / terminal.scrollMax : 0)
        radius: 3
        color: root.themePalette.length > 2 ? root.themePalette[2] : root.themeColor
      }
    }

    // New-output indicator: shown when output arrives while scrolled up.
    Rectangle {
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      anchors.rightMargin: 14
      anchors.bottomMargin: 12
      width: 110
      height: 26
      radius: 13
      color: root.themePalette.length > 2 ? root.themePalette[2] : root.themeColor
      opacity: 0.9
      visible: terminal.newOutputPending && !root.suspended
      Text {
        anchors.centerIn: parent
        text: "New output ↓"
        color: root.themePalette.length > 0 ? root.themePalette[0] : "#1e1e2e"
        font.family: root.fontFamily
        font.pixelSize: Math.max(9, root.fontSize - 3)
      }
      MouseArea {
        anchors.fill: parent
        onClicked: terminal.scrollToBottom()
      }
    }

    // Close affordance for split panes.
    Rectangle {
      anchors.top: parent.top
      anchors.right: parent.right
      anchors.topMargin: 2
      anchors.rightMargin: 12
      width: 18
      height: 18
      radius: 3
      color: "#000000"
      opacity: 0.7
      visible: root.showCloseButton && !root.suspended
      Text {
        anchors.centerIn: parent
        text: "×"
        color: "#ffffff"
        font.pixelSize: 14
      }
      MouseArea {
        anchors.fill: parent
        onClicked: root.closeRequested()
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

    onCopied: {
      root.copyToastVisible = true
      copyToastTimer.restart()
    }
  }

  // Hide the copy toast after 2 seconds.
  Timer {
    id: copyToastTimer
    interval: 2000
    repeat: false
    running: false
    onTriggered: root.copyToastVisible = false
  }

  property bool copyToastVisible: false
  property string copyToastText: "Copied"
}
