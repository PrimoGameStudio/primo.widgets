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

  readonly property bool enabled: widgetSettings.enabled === true
  readonly property real xRatio: (typeof widgetSettings.xRatio === "number") ? widgetSettings.xRatio : 0.5
  readonly property real yRatio: (typeof widgetSettings.yRatio === "number") ? widgetSettings.yRatio : 0.5
  readonly property int widgetWidth: Math.max(200, Math.round(Number(widgetSettings.width) || 800))
  readonly property int widgetHeight: Math.max(100, Math.round(Number(widgetSettings.height) || 400))
  readonly property real opacityVal: (typeof widgetSettings.opacity === "number") ? widgetSettings.opacity : 0.9
  readonly property string shell: widgetSettings.shell ? String(widgetSettings.shell) : ""
  readonly property string fontFamily: widgetSettings.fontFamily ? String(widgetSettings.fontFamily) : "monospace"
  readonly property real fontSize: (typeof widgetSettings.fontSize === "number") ? widgetSettings.fontSize : 14

  width: widgetWidth
  height: widgetHeight
  x: parent ? Math.round(parent.width * root.xRatio - width / 2) : 0
  y: parent ? Math.round(parent.height * root.yRatio - height / 2) : 0
  // No `visible:` binding here on purpose: Service.qml owns visibility so it
  // can AND in the per-workspace gate.
  opacity: opacityVal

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

    // Focus follows the workspace-visible state; clicking the pane focuses it.
    focus: root.enabled && root.workspaceVisible

    // Key events are handled by TerminalItem::keyPressEvent/keyReleaseEvent in
    // C++ so the real character text (needed by libghostty-vt's encoder) is
    // preserved; a QML Keys handler would also duplicate each event.

    // Forward mouse events.
    MouseArea {
      anchors.fill: parent
      enabled: root.enabled && root.workspaceVisible
      onPressed: terminal.mousePress(mouse.x, mouse.y, mouse.button, (mouse.modifiers & Qt.ShiftModifier ? 1 : 0) | (mouse.modifiers & Qt.ControlModifier ? 2 : 0) | (mouse.modifiers & Qt.AltModifier ? 4 : 0) | (mouse.modifiers & Qt.MetaModifier ? 8 : 0))
      onReleased: terminal.mouseRelease(mouse.x, mouse.y, mouse.button, (mouse.modifiers & Qt.ShiftModifier ? 1 : 0) | (mouse.modifiers & Qt.ControlModifier ? 2 : 0) | (mouse.modifiers & Qt.AltModifier ? 4 : 0) | (mouse.modifiers & Qt.MetaModifier ? 8 : 0))
      onWheel: terminal.mouseWheel(mouse.x, mouse.y, wheel.angleDeltaX, wheel.angleDeltaY)
      onClicked: {
        terminal.focusIn()
        root.focusRequested()
      }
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
  }
}
