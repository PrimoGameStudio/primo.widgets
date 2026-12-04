import QtQuick

// Power Flow widget - the Omarchy Power Flow dashboard rendered on the
// desktop layer. Adapted from that plugin's PowerFlowWidget.qml with qs.Ui
// styling replaced by plain QtQuick and the host's theme palette. Display-only
// and click-through: no bar icon, popup, or input mask. Visibility and the
// collector lifecycle are owned by Service.qml / PowerFlowSource.
Item {
  id: root

  property var widgetSettings: ({})
  property color themeColor: "#ffffff"
  property var themePalette: []
  // Set by the host from the per-output active workspace; a hidden widget
  // must also stop its collector, not just stop painting.
  property bool workspaceVisible: true

  readonly property bool enabled: widgetSettings.enabled === true
  readonly property real xRatio: (typeof widgetSettings.xRatio === "number") ? widgetSettings.xRatio : 0.5
  readonly property real yRatio: (typeof widgetSettings.yRatio === "number") ? widgetSettings.yRatio : 0.2
  readonly property int widgetWidth: Math.max(320, Math.round(Number(widgetSettings.width) || 560))
  readonly property int widgetHeight: Math.max(240, Math.round(Number(widgetSettings.height) || 360))
  readonly property real opacityVal: (typeof widgetSettings.opacity === "number") ? widgetSettings.opacity : 0.9
  readonly property string fontFamily: widgetSettings.fontFamily === "system"
    ? ""
    : (widgetSettings.fontFamily ? String(widgetSettings.fontFamily) : "Inter Variable")
  readonly property color foreground: widgetSettings.color ? Qt.color(widgetSettings.color) : themeColor
  readonly property color dimmed: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.55)
  readonly property color accent: paletteColor(2, foreground)
  readonly property color urgent: paletteColor(3, Qt.color("#ff6b6b"))
  readonly property color muted: paletteColor(0, dimmed)
  readonly property bool reduceMotion: widgetSettings.reduceMotion === true
  readonly property bool showDetails: widgetSettings.showDetails === true
  readonly property string collectorPath: (typeof widgetSettings.collectorPath === "string" && widgetSettings.collectorPath)
    ? String(widgetSettings.collectorPath)
    : ""

  readonly property real uiScale: Math.max(0.6, root.height / 360)
  readonly property int headerH: Math.round(44 * uiScale)
  readonly property int bodyGap: Math.round(14 * uiScale)
  readonly property int bodyH: Math.max(80, root.height - headerH - bodyGap)
  readonly property int margin: Math.round(12 * uiScale)
  readonly property int hubW: Math.max(Math.round(110 * uiScale), Math.round(root.width * 0.26))
  readonly property int cordGap: Math.round(26 * uiScale)
  readonly property int tileW: Math.max(120, root.width - 2 * margin - hubW - cordGap)
  readonly property int nodeGap: Math.max(2, Math.round(10 * uiScale))
  readonly property int tileH: Math.max(42, Math.floor((bodyH - 3 * nodeGap) / 4))
  readonly property real titleSize: Math.round(16 * uiScale)
  readonly property real bodySize: Math.round(13 * uiScale)
  readonly property real smallSize: Math.round(11 * uiScale)
  readonly property real captionSize: Math.max(9, Math.round(10 * uiScale))
  readonly property real displaySize: Math.round(21 * uiScale)

  width: widgetWidth
  height: widgetHeight
  x: parent ? Math.round(parent.width * root.xRatio - width / 2) : 0
  y: parent ? Math.round(parent.height * root.yRatio - height / 2) : 0
  // No `visible:` binding here on purpose: Service.qml owns visibility so it
  // can AND in the per-workspace gate.
  opacity: opacityVal

  function paletteColor(i, fallback) {
    var p = root.themePalette
    if (p && p.length > i && p[i]) return p[i]
    return fallback
  }

  function fieldFor(id, key) {
    var c = root.componentById(id)
    if (!c || c[key] === undefined) return null
    return c[key]
  }

  function componentById(id) {
    var list = collector.componentsData
    for (var i = 0; i < list.length; i++) {
      if (list[i] && list[i].id === id) return list[i]
    }
    return null
  }

  function cordY(id) {
    var i = collector.canonicalIds.indexOf(id)
    if (i < 0) i = 0
    return i * (tileH + nodeGap) + tileH / 2
  }

  function sourceName() {
    var mode = collector.sourceData && collector.sourceData.power_mode ? String(collector.sourceData.power_mode).toLowerCase() : ""
    if (mode === "ac") return "AC POWER"
    if (mode === "battery") return "BATTERY"
    if (collector.sourceData && collector.sourceData.name && mode !== "unknown") return String(collector.sourceData.name).toUpperCase()
    return "SYSTEM"
  }

  function statusText() {
    if (collector.permanentFailure) return "ERROR"
    if (collector.retrying) return "RETRYING"
    if (collector.stale) return "STALE"
    if (collector.dataLoaded) return "LIVE"
    return "OFFLINE"
  }

  function statusColor() {
    if (collector.permanentFailure || collector.stale) return root.urgent
    if (collector.retrying || collector.dataLoaded) return root.accent
    return root.dimmed
  }

  function formatWatts(w, kind) {
    if (w === null || w === undefined) return "—"
    var n = Number(w)
    if (!isFinite(n)) return "—"
    var prefix = kind === "modeled" ? "~" : ""
    if (n < 10) return prefix + n.toLocaleString(Qt.locale(), "f", 1) + " W"
    return prefix + Math.round(n).toLocaleString(Qt.locale(), "f", 0) + " W"
  }

  function formatSourceTotal() {
    var kind = collector.sourceData && collector.sourceData.total_draw_kind ? String(collector.sourceData.total_draw_kind) : "none"
    if (!collector.dataLoaded || kind === "none") return "—"
    var prefix = (kind === "modeled" || kind === "mixed") ? "~" : ""
    var n = Number(collector.sourceData && collector.sourceData.total_draw_w)
    if (!isFinite(n)) return prefix + "—"
    if (n < 10) return prefix + n.toLocaleString(Qt.locale(), "f", 1) + " W"
    return prefix + Math.round(n).toLocaleString(Qt.locale(), "f", 0) + " W"
  }

  function labelFor(id) {
    var c = root.componentById(id)
    return c && c.label ? String(c.label).toUpperCase() : id.toUpperCase()
  }

  function wattsFor(id) {
    var c = root.componentById(id)
    if (!c || !collector.dataLoaded) return collector.dataLoaded ? "unavailable" : "—"
    return root.formatWatts(c.draw_w, c.draw_kind)
  }

  function loadFor(id) {
    if (!collector.dataLoaded) return "—"
    var c = root.componentById(id)
    if (!c) return "unavailable"
    if (id === "cpu") return c.utilization_percent + "% load"
    if (id === "ram") return c.utilization_percent + "% used"
    return c.activity_percent + "%"
  }

  function fractionFor(id) {
    var c = root.componentById(id)
    if (!c) return 0
    if (id === "cpu" || id === "ram") return Math.max(0, Math.min(1, c.utilization_percent / 100))
    return Math.max(0, Math.min(1, c.activity_percent / 100))
  }

  function formatBytes(bytes) {
    var n = Number(bytes)
    if (!isFinite(n) || n < 0) return "—"
    if (n < 1024) return n.toFixed(0) + " B"
    if (n < 1024 * 1024) return (n / 1024).toFixed(1) + " KiB"
    if (n < 1024 * 1024 * 1024) return (n / (1024 * 1024)).toFixed(1) + " MiB"
    return (n / (1024 * 1024 * 1024)).toFixed(1) + " GiB"
  }

  function detailsFor(id) {
    var c = root.componentById(id)
    if (!c || !root.showDetails) return ""
    var parts = []
    var tp = c.top_process
    if (tp && typeof tp === "object") {
      var name = tp.name !== undefined ? String(tp.name) : "unknown"
      if (id === "cpu") {
        var value = Number(tp.value)
        if (isFinite(value)) {
          var text = "Top: " + name + " " + value.toFixed(1) + "%"
          var core = Number(tp.core_percent)
          if (isFinite(core)) text += " (" + core.toFixed(0) + "% core)"
          parts.push(text)
        }
      } else if (id === "ram") {
        var bytes = Number(tp.value)
        if (isFinite(bytes)) parts.push("RSS: " + name + " " + root.formatBytes(bytes))
      }
    }
    if (c.draw_source) parts.push("src: " + c.draw_source)
    if (c.model && c.model.id !== undefined) parts.push("model: " + String(c.model.id))
    if (c.uncertainty_percent > 0) parts.push("±" + c.uncertainty_percent + "%")
    return parts.join(" · ")
  }

  readonly property string dominantId: {
    var bestId = ""
    var bestW = -1
    for (var i = 0; i < collector.componentsData.length; i++) {
      var c = collector.componentsData[i]
      if (!c) continue
      var w = c.draw_w !== undefined && c.draw_w !== null && isFinite(Number(c.draw_w)) ? Number(c.draw_w) : 0
      if (w > 0 && w > bestW) {
        bestW = w
        bestId = c.id
      }
    }
    if (bestId !== "") return bestId
    for (var j = 0; j < collector.componentsData.length; j++) {
      var d = collector.componentsData[j]
      if (!d) continue
      var pct = (d.id === "cpu" || d.id === "ram") ? Number(d.utilization_percent) || 0 : Number(d.activity_percent) || 0
      if (pct > 0 && pct > bestW) {
        bestW = pct
        bestId = d.id
      }
    }
    return bestId
  }

  readonly property real sourceTotalW: collector.sourceData && isFinite(Number(collector.sourceData.total_draw_w)) ? Number(collector.sourceData.total_draw_w) : 0
  readonly property real maxComponentDrawW: {
    var max = 0
    for (var i = 0; i < collector.componentsData.length; i++) {
      var c = collector.componentsData[i]
      var w = c && c.draw_w !== undefined && c.draw_w !== null && isFinite(Number(c.draw_w)) ? Number(c.draw_w) : 0
      if (w > max) max = w
    }
    return max
  }
  readonly property real maxShare: root.sourceTotalW > 0 ? root.maxComponentDrawW / root.sourceTotalW : 0

  PowerFlowSource {
    id: collector

    active: root.enabled && root.workspaceVisible
    collectorPath: root.collectorPath
  }

  Component.onCompleted: console.log("primo.widgets PowerFlow enabled=" + root.enabled + " active=" + collector.active + " binary=" + collector.binaryPath)

  Column {
    id: layout
    anchors.fill: parent
    clip: true

    Item {
      id: header
      width: parent.width
      height: headerH

      Row {
        anchors.left: parent.left
        anchors.leftMargin: margin
        anchors.verticalCenter: parent.verticalCenter
        spacing: Math.round(8 * uiScale)

        Rectangle {
          width: Math.max(6, Math.round(8 * uiScale))
          height: width
          radius: width / 2
          color: root.accent
          anchors.verticalCenter: parent.verticalCenter
        }

        Text {
          text: "POWER FLOW"
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: root.titleSize
          font.bold: true
          anchors.verticalCenter: parent.verticalCenter
        }

        Text {
          text: root.statusText()
          color: root.statusColor()
          font.family: root.fontFamily
          font.pixelSize: root.smallSize
          font.bold: true
          anchors.verticalCenter: parent.verticalCenter
        }

        Text {
          text: "·"
          color: root.dimmed
          font.family: root.fontFamily
          font.pixelSize: root.smallSize
          anchors.verticalCenter: parent.verticalCenter
        }

        Text {
          text: "~ estimated  ·  exact measured"
          color: root.dimmed
          font.family: root.fontFamily
          font.pixelSize: root.captionSize
          anchors.verticalCenter: parent.verticalCenter
        }
      }

      Text {
        visible: collector.faultText !== ""
        anchors.left: parent.left
        anchors.leftMargin: margin
        anchors.right: parent.right
        anchors.rightMargin: margin
        anchors.bottom: parent.bottom
        text: collector.faultText
        color: root.urgent
        font.family: root.fontFamily
        font.pixelSize: root.captionSize
        elide: Text.ElideRight
      }
    }

    Item {
      id: body
      width: parent.width
      height: bodyH

      Rectangle {
        id: hub
        x: margin
        y: 0
        width: hubW
        height: bodyH
        radius: Math.round(8 * uiScale)
        color: Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.06)
        border.color: Qt.rgba(root.dimmed.r, root.dimmed.g, root.dimmed.b, 0.35)
        border.width: 1

        Column {
          anchors.centerIn: parent
          spacing: Math.max(1, Math.round(6 * uiScale))
          width: parent.width - 2 * margin

          Text {
            text: root.sourceName()
            color: collector.stale ? root.dimmed : root.accent
            font.family: root.fontFamily
            font.pixelSize: root.smallSize
            font.bold: true
            font.letterSpacing: 1.2
            horizontalAlignment: Text.AlignHCenter
            anchors.horizontalCenter: parent.horizontalCenter
            elide: Text.ElideRight
            width: parent.width
          }

          Text {
            text: collector.dataLoaded ? (collector.stale ? "—" : root.formatSourceTotal()) : "—"
            color: collector.dataLoaded ? (collector.stale ? root.dimmed : root.accent) : root.dimmed
            font.family: root.fontFamily
            font.pixelSize: root.displaySize
            font.bold: true
            horizontalAlignment: Text.AlignHCenter
            anchors.horizontalCenter: parent.horizontalCenter
            elide: Text.ElideRight
            width: parent.width
          }

          Text {
            visible: collector.dataLoaded && !collector.stale && collector.sourceData && Number(collector.sourceData.battery_percentage) >= 0
            text: Math.round(Number(collector.sourceData.battery_percentage)) + "% battery"
            color: root.dimmed
            font.family: root.fontFamily
            font.pixelSize: root.captionSize
            horizontalAlignment: Text.AlignHCenter
            anchors.horizontalCenter: parent.horizontalCenter
          }

          Text {
            visible: collector.stale
            text: "STALE"
            color: root.urgent
            font.family: root.fontFamily
            font.pixelSize: root.captionSize
            font.bold: true
            horizontalAlignment: Text.AlignHCenter
            anchors.horizontalCenter: parent.horizontalCenter
          }
        }

        Rectangle {
          anchors.verticalCenter: parent.verticalCenter
          x: parent.width - width / 2
          width: Math.max(6, Math.round(12 * uiScale))
          height: width
          radius: width / 2
          color: collector.dataLoaded ? root.accent : root.foreground
          opacity: collector.dataLoaded ? 0.9 : 0.35
          border.color: root.foreground
          border.width: 1
        }
      }

      Item {
        anchors.fill: parent
        z: -1

        Repeater {
          model: collector.canonicalIds

          PowerFlowCord {
            required property string modelData

            scaleFactor: root.uiScale
            startX: hub.x + hub.width
            startY: hub.y + hub.height / 2
            endX: tilesColumn.x
            endY: root.cordY(modelData)
            drawW: root.fieldFor(modelData, "draw_w")
            maxW: root.fieldFor(modelData, "max_w")
            drawKind: root.fieldFor(modelData, "draw_kind") || "measured"
            utilizationPercent: Number(root.fieldFor(modelData, "utilization_percent")) || 0
            activityPercent: Number(root.fieldFor(modelData, "activity_percent")) || 0
            sourceTotalW: root.sourceTotalW
            maxShare: root.maxShare
            isDominant: root.dominantId === modelData && collector.dataLoaded && !collector.stale
            available: !!root.componentById(modelData)
            dataLoaded: collector.dataLoaded
            stale: collector.stale
            reduceMotion: root.reduceMotion
            foreground: root.foreground
            dimmed: root.dimmed
            accent: root.accent
          }
        }
      }

      Column {
        id: tilesColumn

        x: margin + hubW + cordGap
        y: 0
        width: tileW
        spacing: nodeGap

        Repeater {
          model: collector.canonicalIds

          Rectangle {
            id: tile

            required property string modelData

            width: tileW
            height: tileH
            radius: Math.round(8 * uiScale)
            color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.04)
            border.color: Qt.rgba(root.dimmed.r, root.dimmed.g, root.dimmed.b, 0.35)
            border.width: 1

            readonly property bool available: !!root.componentById(modelData)
            readonly property bool isDominant: root.dominantId === modelData && collector.dataLoaded && !collector.stale
            readonly property real displayFraction: root.fractionFor(modelData)

            Column {
              anchors.fill: parent
              anchors.margins: Math.round(10 * uiScale)
              spacing: Math.max(0, Math.round(1 * uiScale))

              Text {
                text: root.labelFor(modelData)
                color: tile.available ? root.foreground : root.dimmed
                font.family: root.fontFamily
                font.pixelSize: root.bodySize
                font.bold: true
                elide: Text.ElideRight
                width: parent.width
              }

              Text {
                text: root.wattsFor(modelData)
                color: tile.available && root.fieldFor(modelData, "draw_w") !== null && Number(root.fieldFor(modelData, "draw_w")) > 0
                  ? root.accent
                  : (tile.available ? root.foreground : root.dimmed)
                font.family: root.fontFamily
                font.pixelSize: root.bodySize
                font.bold: true
                elide: Text.ElideRight
                width: parent.width
              }

              Text {
                text: root.loadFor(modelData)
                color: root.dimmed
                font.family: root.fontFamily
                font.pixelSize: root.captionSize
                elide: Text.ElideRight
                width: parent.width
              }

              Text {
                visible: text !== ""
                text: root.detailsFor(modelData)
                color: root.muted
                font.family: root.fontFamily
                font.pixelSize: Math.max(8, root.captionSize - 1)
                elide: Text.ElideRight
                width: parent.width
              }
            }

            Rectangle {
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.bottom: parent.bottom
              anchors.leftMargin: Math.round(10 * uiScale)
              anchors.rightMargin: Math.round(10 * uiScale)
              anchors.bottomMargin: Math.max(2, Math.round(5 * uiScale))
              height: Math.max(2, Math.round(3 * uiScale))
              radius: height / 2
              color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.15)

              Rectangle {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                height: parent.height
                radius: parent.radius
                width: Math.max(height, parent.width * parent.parent.displayFraction)
                color: parent.parent.displayFraction > 0 ? root.accent : root.dimmed

                Behavior on width {
                  NumberAnimation {
                    duration: root.reduceMotion ? 0 : 300
                    easing.type: Easing.OutCubic
                  }
                }
              }
            }

            Rectangle {
              anchors.verticalCenter: parent.verticalCenter
              x: -width / 2
              width: Math.max(6, Math.round(10 * uiScale))
              height: width
              radius: width / 2
              color: tile.available ? root.accent : root.dimmed
              opacity: tile.available ? 0.9 : 0.25
              border.color: root.foreground
              border.width: tile.available ? 1 : 0
            }

            Rectangle {
              id: pulseBorder

              anchors.fill: parent
              anchors.margins: -2
              radius: parent.radius + 2
              color: "transparent"
              visible: parent.isDominant
              border.color: Qt.rgba(root.accent.r, root.accent.g, root.accent.b, root.reduceMotion ? 0.85 : 0.4 + 0.6 * pulseProgress)
              border.width: Math.max(1, Math.round((1 + pulseProgress) * uiScale))

              property real pulseProgress: 0

              SequentialAnimation {
                loops: Animation.Infinite
                running: tile.isDominant && !root.reduceMotion

                NumberAnimation {
                  target: pulseBorder
                  property: "pulseProgress"
                  from: 0
                  to: 1
                  duration: 1100
                  easing.type: Easing.InOutSine
                }
                NumberAnimation {
                  target: pulseBorder
                  property: "pulseProgress"
                  from: 1
                  to: 0
                  duration: 1100
                  easing.type: Easing.InOutSine
                }
              }
            }
          }
        }
      }
    }
  }
}
