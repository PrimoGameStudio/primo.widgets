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
  // Ctrl+F, Ctrl+L and the Ctrl+Shift shortcuts are intercepted in C++
  // (keyPressEvent) and emitted as signals from TerminalItem.
  Keys.enabled: true
  Keys.onPressed: {
    if (event.key === Qt.Key_Escape && root.findVisible) {
      event.accepted = true
      root.hideFindBar()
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
  readonly property bool exitClearsScreen: widgetSettings.exitClearsScreen !== false
  readonly property int cursorStyle: {
    var v = String(widgetSettings.cursorStyle || "").toLowerCase()
    if (v === "bar") return 0
    if (v === "block") return 1
    if (v === "underline") return 2
    if (v === "hollow") return 3
    return -1 // follow the terminal's DECSCUSR
  }

  // Stable, monotonic ids: pane objects are reused across tab switches so
  // their shells survive.
  property int nextUid: 1

  // Tab model: each tab has a title and a list of panes.
  // Each pane has its own shell/font/etc. settings (overrides widget defaults).
  property var tabs: [
    {
      uid: 0,
      title: "Terminal",
      panes: [
        { uid: 0, enabled: true, shell: root.shell, fontFamily: root.fontFamily, fontSize: root.fontSize,
          lineHeight: root.lineHeight, padding: root.padding,
          cursorStyle: root.cursorStyle, cursorBlink: root.cursorBlink }
      ]
    }
  ]
  property int activeTab: 0
  readonly property int activeTabUid: tabs[activeTab] ? tabs[activeTab].uid : -1

  // Split direction for the active tab's pane layout: "none", "horizontal", "vertical".
  property string splitDirection: "none"

  // The currently focused TerminalPane (set by each pane's focusRequested signal).
  property var focusedPane: null

  // Live pane items, keyed by pane uid. Destroyed only when their tab/pane is
  // actually closed — not when switching tabs or changing split direction.
  property var paneItems: []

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

  // OSC 0/2 titles (or shortened OSC 7 paths), keyed by pane uid. Reassigned
  // as a whole so tab-label bindings re-evaluate when a title changes.
  property var paneTitles: ({})

  width: widgetWidth
  height: widgetHeight
  x: parent ? Math.round(parent.width * root.xRatio - width / 2) : 0
  y: parent ? Math.round(parent.height * root.yRatio - height / 2) : 0
  // No `visible:` binding here on purpose: Service.qml owns visibility so it
  // can AND in the per-workspace gate.

  // ------------------------------------------------------------------
  // Pane objects (created once, reparented/resized on layout changes).
  // ------------------------------------------------------------------

  Component {
    id: paneComponent
    TerminalPane {
      property int paneUid: -1
      property int tabUid: -1

      // Dynamically created panes are appended after the declarative tab bar
      // and find bar; keep them explicitly below those overlays.
      z: 0

      enabled: root.enabled && settings.enabled === true
      suspended: tabUid !== root.activeTabUid || !root.workspaceVisible || !root.visible
      opacityVal: root.opacityVal
      exitClearsScreen: root.exitClearsScreen
      themeColor: root.themeColor
      themePalette: root.themePalette
      workspaceVisible: root.workspaceVisible

      onFocusRequested: {
        // Store the TerminalItem itself: the find bar calls its search API
        // directly (setSearchNeedle/searchNext/clearSearch/...).
        root.focusedPane = pane.terminalItem
        root.focusRequested()
      }
      onFindRequested: root.showFindBar()
      onTitleChanged: root.setPaneTitle(paneUid, title)
      onNewTabRequested: root.newTab()
      onSplitRequested: root.split(direction)
      onCloseRequested: root.closePaneAtUid(paneUid)
    }
  }

  function makePaneSettings() {
    return {
      uid: root.nextUid++,
      enabled: true,
      shell: root.shell, fontFamily: root.fontFamily, fontSize: root.fontSize,
      lineHeight: root.lineHeight, padding: root.padding,
      cursorStyle: root.cursorStyle, cursorBlink: root.cursorBlink
    }
  }

  // Live terminal titles (OSC 0/2) and working directories (OSC 7).
  function setPaneTitle(uid, title) {
    var current = root.paneTitles[uid] || ""
    if (current === title) return
    var updated = {}
    for (var key in root.paneTitles) updated[key] = root.paneTitles[key]
    if (title && title.length > 0) updated[uid] = title
    else delete updated[uid]
    root.paneTitles = updated
  }

  function titleForTab(tab) {
    if (!tab || !tab.panes || tab.panes.length === 0) return ""
    var focusedUid = -1
    for (var i = 0; i < root.paneItems.length; ++i) {
      var entry = root.paneItems[i]
      if (entry.item && entry.item.terminalItem === root.focusedPane) {
        focusedUid = entry.uid
        break
      }
    }
    for (var p = 0; p < tab.panes.length; ++p) {
      if (tab.panes[p].uid === focusedUid) {
        var focusedTitle = root.paneTitles[focusedUid]
        return (focusedTitle && focusedTitle.length > 0) ? focusedTitle : tab.title
      }
    }
    var firstTitle = root.paneTitles[tab.panes[0].uid]
    return (firstTitle && firstTitle.length > 0) ? firstTitle : tab.title
  }

  function syncPaneItems() {
    var desired = []
    for (var t = 0; t < root.tabs.length; ++t) {
      var tab = root.tabs[t]
      for (var p = 0; p < tab.panes.length; ++p) {
        desired.push({ uid: tab.panes[p].uid, tabUid: tab.uid, settings: tab.panes[p] })
      }
    }

    // Destroy panes whose tab/pane was closed.
    for (var i = root.paneItems.length - 1; i >= 0; --i) {
      var keep = false
      for (var d = 0; d < desired.length; ++d) {
        if (desired[d].uid === root.paneItems[i].uid) { keep = true; break }
      }
      if (!keep) {
        if (root.focusedPane === root.paneItems[i].item) root.focusedPane = null
        root.paneItems[i].item.destroy()
        root.paneItems.splice(i, 1)
      }
    }

    // Create missing panes; update existing ones in place.
    for (var d = 0; d < desired.length; ++d) {
      var entry = null
      for (var i = 0; i < root.paneItems.length; ++i) {
        if (root.paneItems[i].uid === desired[d].uid) { entry = root.paneItems[i]; break }
      }
      if (!entry) {
        var obj = paneComponent.createObject(root, {
          paneUid: desired[d].uid,
          tabUid: desired[d].tabUid,
          settings: desired[d].settings
        })
        root.paneItems.push({ uid: desired[d].uid, item: obj })
      } else {
        entry.item.tabUid = desired[d].tabUid
        entry.item.settings = desired[d].settings
      }
    }
    root.layoutPanes()
  }

  function layoutPanes() {
    var active = []
    for (var i = 0; i < root.paneItems.length; ++i) {
      var entry = root.paneItems[i]
      var isActive = entry.item.tabUid === root.activeTabUid
      entry.item.visible = isActive && root.workspaceVisible
      entry.item.suspended = !isActive || !root.workspaceVisible || !root.visible
      if (isActive) active.push(entry.item)
    }

    var n = active.length
    var single = (n <= 1 || root.splitDirection === "none")
    // The tab bar overlays the top 24px; keep terminal content below it.
    var top = root.tabs.length > 1 ? 24 : 0
    var availH = Math.max(1, root.height - top)
    for (var j = 0; j < n; ++j) {
      var p = active[j]
      if (single) {
        p.x = 0; p.y = top; p.width = root.width; p.height = availH
      } else if (root.splitDirection === "horizontal") {
        var w = (root.width - (n - 1)) / n
        p.x = j * (w + 1); p.y = top; p.width = w; p.height = availH
      } else {
        var h = (availH - (n - 1)) / n
        p.x = 0; p.y = top + j * (h + 1); p.width = root.width; p.height = h
      }
      p.showCloseButton = !single
    }

    if (root.focusedPane && !root.focusedPane.visible && active.length > 0) {
      root.focusedPane = null
      active[0].refocus()
    }
  }

  onTabsChanged: Qt.callLater(root.syncPaneItems)
  onActiveTabChanged: Qt.callLater(root.syncPaneItems)
  onEnabledChanged: Qt.callLater(root.syncPaneItems)
  onSplitDirectionChanged: Qt.callLater(root.layoutPanes)
  onWorkspaceVisibleChanged: Qt.callLater(root.layoutPanes)
  onWidthChanged: Qt.callLater(root.layoutPanes)
  onHeightChanged: Qt.callLater(root.layoutPanes)
  Component.onCompleted: root.syncPaneItems()

  // ------------------------------------------------------------------
  // Tab bar - shown when there is more than one tab.
  // ------------------------------------------------------------------
  Rectangle {
    id: tabBar
    z: 1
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
            text: root.titleForTab(modelData)
            color: (model.index === root.activeTab) ? "#000000" : "#cccccc"
            font.pixelSize: 10
            elide: Text.ElideRight
          }
          Rectangle {
            // Above the full-tab MouseArea declared below it, so the × gets
            // the click instead of merely selecting the tab.
            z: 1
            anchors.right: parent.right
            anchors.rightMargin: 2
            anchors.verticalCenter: parent.verticalCenter
            width: 16
            height: 16
            color: "transparent"
            Text {
              anchors.centerIn: parent
              text: "×"
              color: (model.index === root.activeTab) ? "#000000" : "#cccccc"
              font.pixelSize: 12
            }
            MouseArea {
              anchors.fill: parent
              onPressed: mouse.accepted = true
              onClicked: root.closeTabAt(model.index)
            }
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
    z: 2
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
            root.hideFindBar()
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
    var newTabs = root.tabs.slice()
    newTabs.push({
      uid: root.nextUid++,
      title: "Terminal " + (newTabs.length + 1),
      panes: [ root.makePaneSettings() ]
    })
    root.tabs = newTabs
    root.activeTab = newTabs.length - 1
    root.splitDirection = "none"
  }

  // Split the active tab's pane layout.
  function split(direction) {
    if (direction !== "horizontal" && direction !== "vertical") return
    var tab = root.tabs[root.activeTab]
    if (!tab || tab.panes.length === 0) return
    var newTabs = root.tabs.slice()
    var newPanes = tab.panes.slice()
    newPanes.push(root.makePaneSettings())
    newTabs[root.activeTab] = { uid: tab.uid, title: tab.title, panes: newPanes }
    root.tabs = newTabs
    root.splitDirection = direction
  }

  // Close a pane from the active tab.
  function closePane(index) {
    var tab = root.tabs[root.activeTab]
    if (!tab || tab.panes.length <= 1) return
    var newTabs = root.tabs.slice()
    var newPanes = tab.panes.slice()
    newPanes.splice(index, 1)
    newTabs[root.activeTab] = { uid: tab.uid, title: tab.title, panes: newPanes }
    root.tabs = newTabs
    if (newPanes.length === 1) root.splitDirection = "none"
  }

  function closePaneAtUid(uid) {
    var tab = root.tabs[root.activeTab]
    if (!tab) return
    for (var i = 0; i < tab.panes.length; ++i) {
      if (tab.panes[i].uid === uid) {
        root.closePane(i)
        return
      }
    }
  }

  // Close a specific tab (from its × button).
  function closeTabAt(index) {
    if (root.tabs.length <= 1) return
    var newTabs = root.tabs.slice()
    newTabs.splice(index, 1)
    root.tabs = newTabs
    if (root.activeTab > index) root.activeTab--
    if (root.activeTab >= newTabs.length) root.activeTab = newTabs.length - 1
  }

  // Close the active tab.
  function closeTab() { root.closeTabAt(root.activeTab) }

  // Show the find bar and focus the input.
  function showFindBar() {
    root.findVisible = true
    findInput.focus = true
    findInput.selectAll()
  }

  // Hide the find bar, clear the search and return focus to the pane.
  function hideFindBar() {
    root.findVisible = false
    if (root.focusedPane) {
      root.focusedPane.clearSearch()
      root.focusedPane.forceActiveFocus()
      root.focusedPane.focusIn()
    }
  }
}
