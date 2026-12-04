import QtQuick

// Directional energy cord from the source hub to one component tile. Ported
// from Omarchy Power Flow's AnimatedCord.qml: one Canvas paints the cubic
// Bezier gradient, and small packets travel source -> consumer. Theme colors
// come from the host instead of qs.Ui so this works on the desktop layer.
Item {
  id: root

  required property real startX
  required property real startY
  required property real endX
  required property real endY

  property real scaleFactor: 1
  property var drawW: null
  property var maxW: null
  property var sourceTotalW: null
  property real maxShare: 0
  property bool isDominant: false
  property string drawKind: "measured"
  property int utilizationPercent: 0
  property int activityPercent: 0
  property bool available: true
  property bool dataLoaded: false
  property bool stale: false
  property bool reduceMotion: false
  property color foreground: "#ffffff"
  property color dimmed: "#888888"
  property color accent: "#88aaff"

  readonly property real dx: root.endX - root.startX
  readonly property real dy: root.endY - root.startY
  readonly property real cp1X: root.startX + root.dx * 0.55
  readonly property real cp1Y: root.startY + root.dy * 0.05
  readonly property real cp2X: root.endX - root.dx * 0.55
  readonly property real cp2Y: root.endY - root.dy * 0.05
  readonly property bool inert: !root.dataLoaded || !root.available || root.stale
  readonly property real effectiveDrawW: root.drawW !== null && root.drawW !== undefined && isFinite(Number(root.drawW)) ? Number(root.drawW) : 0
  readonly property real effectiveMaxW: root.maxW !== null && root.maxW !== undefined && Number(root.maxW) > 0 ? Number(root.maxW) : 100
  readonly property real effectiveFraction: {
    if (root.drawW !== null && root.drawW !== undefined && isFinite(Number(root.drawW)))
      return Math.max(0, Math.min(1, Number(root.drawW) / root.effectiveMaxW))

    if (root.utilizationPercent > 0) return root.utilizationPercent / 100
    return root.activityPercent / 100
  }
  readonly property real sourceTotal: root.sourceTotalW !== null && root.sourceTotalW !== undefined && isFinite(Number(root.sourceTotalW)) ? Number(root.sourceTotalW) : 0
  readonly property real shareFraction: root.sourceTotal > 0 ? Math.max(0, Math.min(1, root.effectiveDrawW / root.sourceTotal)) : root.effectiveFraction
  // Normalize so the dominant branch reads as full while tiny ones stay visible.
  readonly property real visualFraction: root.maxShare > 0
    ? Math.max(0.04, Math.min(1, root.shareFraction / root.maxShare))
    : Math.max(0.04, Math.min(1, root.shareFraction))
  readonly property real strokeWidth: {
    var lo = Math.max(1.2, 1.5 * root.scaleFactor)
    var hi = Math.max(lo, 4.25 * root.scaleFactor)
    var base = lo + (hi - lo) * root.visualFraction
    return root.inert ? Math.max(1, base * 0.65) : base
  }
  readonly property real baseDuration: 2600
  readonly property real fastDuration: 280
  readonly property real targetDuration: {
    if (root.inert || root.visualFraction <= 0.005) return root.baseDuration
    var f = Math.pow(root.visualFraction, 0.45)
    return root.fastDuration + (root.baseDuration - root.fastDuration) * (1 - f)
  }

  function bezierX(t) {
    var u = 1 - t
    return u * u * u * root.startX + 3 * u * u * t * root.cp1X + 3 * u * t * t * root.cp2X + t * t * t * root.endX
  }

  function bezierY(t) {
    var u = 1 - t
    return u * u * u * root.startY + 3 * u * u * t * root.cp1Y + 3 * u * t * t * root.cp2Y + t * t * t * root.endY
  }

  function withAlpha(c, a) {
    return Qt.rgba(c.r, c.g, c.b, Math.max(0, Math.min(1, a)))
  }

  function cssColor(c) {
    return "rgba(" + Math.round(c.r * 255) + "," + Math.round(c.g * 255) + "," + Math.round(c.b * 255) + "," + c.a.toFixed(3) + ")"
  }

  function gradientEndColor() {
    var vf = Math.max(0, Math.min(1, root.visualFraction))
    var mix = Math.pow(vf, 0.7)
    var a = 0.22 + 0.7 * vf
    if (root.inert) a *= 0.5
    return Qt.rgba(
      (1 - mix) * root.foreground.r + mix * root.accent.r,
      (1 - mix) * root.foreground.g + mix * root.accent.g,
      (1 - mix) * root.foreground.b + mix * root.accent.b,
      a
    )
  }

  function repaint() {
    if (gradientCanvas) gradientCanvas.requestPaint()
  }

  anchors.fill: parent
  onStartXChanged: root.repaint()
  onStartYChanged: root.repaint()
  onEndXChanged: root.repaint()
  onEndYChanged: root.repaint()
  onVisualFractionChanged: root.repaint()
  onStrokeWidthChanged: root.repaint()
  onInertChanged: root.repaint()
  onForegroundChanged: root.repaint()
  onDimmedChanged: root.repaint()
  onAccentChanged: root.repaint()
  onIsDominantChanged: root.repaint()
  Component.onCompleted: root.repaint()

  Canvas {
    id: gradientCanvas

    anchors.fill: parent
    enabled: false
    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()
    onVisibleChanged: {
      if (visible) requestPaint()
    }
    onPaint: {
      var ctx = getContext("2d")
      ctx.clearRect(0, 0, width, height)
      if (root.isDominant && !root.inert && root.visualFraction > 0.15) {
        ctx.save()
        ctx.beginPath()
        ctx.moveTo(root.startX, root.startY)
        ctx.bezierCurveTo(root.cp1X, root.cp1Y, root.cp2X, root.cp2Y, root.endX, root.endY)
        ctx.lineWidth = root.strokeWidth * 1.9
        ctx.lineCap = "round"
        ctx.strokeStyle = root.cssColor(root.withAlpha(root.accent, 0.1 + 0.1 * root.visualFraction))
        ctx.globalAlpha = 0.5
        ctx.stroke()
        ctx.restore()
      }
      ctx.save()
      ctx.beginPath()
      ctx.moveTo(root.startX, root.startY)
      ctx.bezierCurveTo(root.cp1X, root.cp1Y, root.cp2X, root.cp2Y, root.endX, root.endY)
      ctx.lineWidth = root.strokeWidth
      ctx.lineCap = "round"
      var grad = ctx.createLinearGradient(root.startX, root.startY, root.endX, root.endY)
      grad.addColorStop(0, root.cssColor(root.withAlpha(root.dimmed, root.inert ? 0.09 : 0.18)))
      grad.addColorStop(1, root.cssColor(root.gradientEndColor()))
      ctx.strokeStyle = grad
      ctx.globalAlpha = 1
      ctx.stroke()
      ctx.restore()
    }
  }

  Item {
    anchors.fill: parent
    visible: !root.reduceMotion && !root.inert && root.visualFraction > 0.005

    Repeater {
      model: 3

      Rectangle {
        required property int index
        readonly property real packetSize: Math.max(3, 3 * root.scaleFactor + 4 * root.scaleFactor * Math.pow(Math.max(0, Math.min(1, root.visualFraction)), 0.5))
        property real progress: index / 3

        width: packetSize
        height: packetSize
        radius: width / 2
        color: root.accent
        opacity: 0.95 - index * 0.25 + 0.15 * Math.max(0, Math.min(1, root.visualFraction))
        x: root.bezierX(progress) - width / 2
        y: root.bezierY(progress) - height / 2

        Timer {
          interval: 16
          running: parent.visible
          repeat: true
          onTriggered: {
            var next = parent.progress + interval / root.targetDuration
            parent.progress = next % 1
          }
        }
      }
    }
  }
}
