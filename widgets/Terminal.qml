import QtQuick
import Primo.Terminal

// Terminal widget - an interactive terminal emulator on the desktop layer.
// Supports split panes (horizontal/vertical) and multiple tabs with a tab bar.
// Backed by C++ QML plugin (Primo.Terminal.TerminalItem) via TerminalPane.qml.
// Displayed on the Bottom layer with click-to-focus input.
Item {
  id: root

  signal focusRequested()

  // Keyboard shortcuts: Esc hides the find bar / clears search.
  // Ctrl+F is intercepted in C++ (keyPressEvent) and emitted as findRequested().
  // Ctrl+L clears the screen (handled in C++).
  // Ctrl+Shift+N creates a new tab (handled in C++).
  Keys.enabled: true
  Keys.onPressed: {
    if (event.key === Qt.Key_Escape && root.findVisible) {
      event.accepted = true
      root.findVisible = false
      if (root.focusedPane) root.focusedPane.clearSearch()
    }
    if ((event.modifiers & Qt.ControlModifier) && (event.modifiers & Qt.ShiftModifier) &&
        event.key === Qt.Key_N) {
      event.accepted = true
      root.newTab()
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

  // Tab model: each tab has a title and a list of panes.
  // Each pane has its own shell/font/etc. settings (overrides widget defaults).
  property var tabs: [
    {
      id: 0,
      title: "Terminal",
      panes: [
        { enabled: true, shell: root.shell, fontFamily: root.fontFamily, fontSize: root.fontSize,
          lineHeight: root.lineHeight, padding: root.padding,
          cursorStyle: root.cursorStyle, cursorBlink: root.cursorBlink }
      ]
    }
  ]
  property int activeTab: 0

  // Split direction for the active tab's pane layout: "none", "horizontal", "vertical".
  property string splitDirection: "none"

  // The currently focused TerminalPane (set by each pane's focusRequested signal).
  property var focusedPane: null

  // Whether the widget is visible on the current workspace (set by Service.qml).
  property bool workspaceVisible: true

  // Theme colors (set by Service.qml).
  property color themeColor: "#ffffff"
  property var themePalette: []

  // Per-widget settings from config (set by Service.qml).
  property var widgetSettings: ({})

  // Find-in-terminal overlay (applies to focused pane).
  property bool findVisible: false
  property string findText: ""

  width: widgetWidth
  height: widgetHeight
  x: parent ? Math.round(parent.width * root.xRatio - width / 2) : 0
  y: parent ? Math.round(parent.height * root.yRatio - height / 2) : 0
  // No `visible:` binding here on purpose: Service.qml owns visibility so it
  // can AND in the per-workspace gate.

  // The active tab's panes (re-computed when tabs or activeTab changes).
  property var activePanes: tabs[activeTab] ? tabs[activeTab].panes : []

  // ------------------------------------------------------------------
  // Pane layout components for the active tab.
  // ------------------------------------------------------------------

  Component {
    id: singlePaneComponent
    TerminalPane {
      anchors.fill: parent
      settings: root.activePanes.length > 0 ? root.activePanes[0] : {}
      themeColor: root.themeColor
      themePalette: root.themePalette
      workspaceVisible: root.workspaceVisible
      onFocusRequested: {
        root.focusedPane = terminal
      }
      onFindRequested: root.showFindBar()
    }
  }

  Component {
    id: splitHorizontalComponent
    Row {
      anchors.fill: parent
      spacing: 1
      Repeater {
        model: root.activePanes
        TerminalPane {
          width: parent.width / model.count
          height: parent.height
          settings: modelData
          themeColor: root.themeColor
          themePalette: root.themePalette
          workspaceVisible: root.enabled
          onFocusRequested: {
            root.focusedPane = terminal
          }
          onFindRequested: root.showFindBar()
        }
      }
    }
  }

  Component {
    id: splitVerticalComponent
    Column {
      anchors.fill: parent
      spacing: 1
      Repeater {
        model: root.activePanes
        TerminalPane {
          width: parent.width
          height: parent.height / model.count
          settings: modelData
          themeColor: root.themeColor
          themePalette: root.themePalette
          workspaceVisible: root.enabled
          onFocusRequested: {
            root.focusedPane = terminal
          }
          onFindRequested: root.showFindBar()
        }
      }
    }
  }

  Loader {
    id: paneLoader
    anchors.fill: parent
    sourceComponent: (activePanes.length <= 1 || splitDirection === "none")
      ? singlePaneComponent
      : (splitDirection === "horizontal" ? splitHorizontalComponent : splitVerticalComponent)
  }

  // ------------------------------------------------------------------
  // Tab bar - shown when there is more than one tab.
  // ------------------------------------------------------------------
  Rectangle {
    id: tabBar
    anchors.top: parent.top
    anchors.left: parent.left
    anchors.right: parent.right
    height: 24
    color: "#000000"
    opacity: 0.8
    visible: root.tabs.length > 1

    Row {
      anchors.fill: parent
      spacing: 0

      Repeater {
        model: root.tabs
        Rectangle {
          id: tabButton
          width: 120
          height: 24
          color: (model.index === root.activeTab)
            ? (root.themePalette.length > 2 ? root.themePalette[2] : root.themeColor)
            : "#2a2a3e"
          Text {
            anchors.centerIn: parent
            text: model.title
            color: (model.index === root.activeTab) ? "#000000" : "#cccccc"
            font.pixelSize: 10
            elide: Text.ElideRight
          }
          MouseArea {
            anchors.fill: parent
            onClicked: root.activeTab = model.index
          }
        }
      }

      // New tab button (+)
      Rectangle {
        width: 24
        height: 24
        color: root.themePalette.length > 2 ? root.themePalette[2] : root.themeColor
        Text {
          anchors.centerIn: parent
          text: "+"
          color: "#000000"
          font.pixelSize: 14
        }
        MouseArea {
          anchors.fill: parent
          onClicked: root.newTab()
        }
      }
    }
  }

  // ------------------------------------------------------------------
  // Find bar overlay - appears on Ctrl+F, Esc to hide. Applies to focused pane.
  // ------------------------------------------------------------------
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
          if (root.focusedPane) root.focusedPane.setSearchNeedle(text)
        }
        Keys.onReturnPressed: {
          if (root.focusedPane) root.focusedPane.setSearchNeedle(text)
        }
        Keys.onPressed: {
          if (event.key === Qt.Key_Escape) {
            event.accepted = true
            root.findVisible = false
            if (root.focusedPane) root.focusedPane.clearSearch()
          }
        }
      }

      // Next match button
      Rectangle {
        id: findNext
        width: 30
        height: 24
        radius: 4
        color: "#444444"
        Text {
          anchors.centerIn: parent
          text: "▼"
          color: "#000000"
          font.pixelSize: 12
        }
        MouseArea {
          anchors.fill: parent
          onClicked: {
            if (root.focusedPane) root.focusedPane.searchNext()
          }
        }
      }

      // Previous match button
      Rectangle {
        id: findPrev
        width: 30
        height: 24
        radius: 4
        color: "#444444"
        Text {
          anchors.centerIn: parent
          text: "▲"
          color: "#000000"
          font.pixelSize: 12
        }
        MouseArea {
          anchors.fill: parent
          onClicked: {
            if (root.focusedPane) root.focusedPane.searchPrev()
          }
        }
      }

      Text {
        text: root.focusedPane && root.focusedPane.searchActive
          ? (root.focusedPane.searchSelectedIndex + 1) + " of " + root.focusedPane.searchTotalMatches
          : ""
        color: root.themePalette.length > 2 ? root.themePalette[2] : root.themeColor
        font.family: root.fontFamily
        font.pixelSize: Math.max(9, root.fontSize - 3)
        opacity: 0.8
      }
    }
  }

  // ------------------------------------------------------------------
  // Actions
  // ------------------------------------------------------------------

  // Create a new tab with a single pane using default settings.
  function newTab() {
    var newId = root.tabs.length
    var newTabs = root.tabs.slice()
    newTabs.push({
      id: newId,
      title: "Terminal " + (newId + 1),
      panes: [
        { enabled: true, shell: root.shell, fontFamily: root.fontFamily, fontSize: root.fontSize,
          lineHeight: root.lineHeight, padding: root.padding,
          cursorStyle: root.cursorStyle, cursorBlink: root.cursorBlink }
      ]
    })
    root.tabs = newTabs
    root.activeTab = root.tabs.length - 1
    root.splitDirection = "none"
  }

  // Split the active tab's pane layout.
  function split(direction) {
    var panes = root.tabs[root.activeTab].panes
    if (panes.length === 0) return
    if (direction === "horizontal" || direction === "vertical") {
      var base = panes[0]
      var newPanes = panes.slice()
      newPanes.push({
        enabled: true,
        shell: base.shell, fontFamily: base.fontFamily, fontSize: base.fontSize,
        lineHeight: base.lineHeight, padding: base.padding,
        cursorStyle: base.cursorStyle, cursorBlink: base.cursorBlink
      })
      var newTabs = root.tabs.slice()
      newTabs[root.activeTab] = {
        id: newTabs[root.activeTab].id,
        title: newTabs[root.activeTab].title,
        panes: newPanes
      }
      root.tabs = newTabs
    }
    root.splitDirection = direction
  }

  // Close a pane from the active tab.
  function closePane(index) {
    var panes = root.tabs[root.activeTab].panes
    if (panes.length <= 1) return
    panes.splice(index, 1)
    if (panes.length === 1) root.splitDirection = "none"
  }

  // Close the active tab.
  function closeTab() {
    if (root.tabs.length <= 1) return
    root.tabs.splice(root.activeTab, 1)
    if (root.activeTab >= root.tabs.length) root.activeTab = root.tabs.length - 1
  }

  // Show the find bar and focus the input.
  function showFindBar() {
    root.findVisible = true
    findInput.focus = true
  }
}
