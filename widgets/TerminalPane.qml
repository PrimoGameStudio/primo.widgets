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

  signal focusRequested()
  signal findRequested()
  signal newTabRequested()

  readonly property bool enabled: settings.enabled === true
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

  TerminalItem {
    id: terminal

    anchors.fill: parent
    enabled: root.enabled && root.workspaceVisible
    shell: root.shell
    fontFamily: root.fontFamily
    fontSize: root.fontSize
    foreground: root.themePalette.length > 1 ? root.themePalette[1] : root.themeColor
    background: root.themePalette.length > 0 ? root.themePalette[0] : "#1e1e2e"
    lineHeight: root.lineHeight
    padding: root.padding
    cursorStyle: root.cursorStyle
    cursorBlink: root.cursorBlink

    focus: root.enabled && root.workspaceVisible

    Component.onCompleted: terminal.forceActiveFocus()

    onFindRequested: root.findRequested()
    onNewTabRequested: root.newTabRequested()

    // Key events are handled by TerminalItem::keyPressEvent/keyReleaseEvent in C++.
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

    onCopied: {
      root.copyToastVisible = true
      root.copyToastTimer.restart()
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
