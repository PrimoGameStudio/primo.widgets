import QtQuick
import Quickshell.Io

// Collector bridge for the Power Flow desktop widget. Ported from the
// Omarchy Power Flow bar widget (its Panel/bar bits removed): owns the static
// collector process, validates schema-v2 samples, and exposes a stable state
// for the renderer. `active` is driven by the host so a widget hidden by a
// workspace rule stops polling entirely.
Item {
  id: root

  property bool active: false
  property string collectorPath: ""

  property var sourceData: ({
    "name": "",
    "power_mode": "unknown",
    "battery_status": "",
    "total_draw_w": null,
    "total_draw_kind": "none",
    "battery_percentage": -1
  })
  property var componentsData: []
  property bool dataLoaded: false
  property bool stale: false
  property bool retrying: false
  property bool permanentFailure: false
  property string faultText: ""

  readonly property var canonicalIds: ["cpu", "gpu", "ram", "disk"]
  readonly property var knownDrawKinds: ["measured", "modeled", "mixed", "none"]
  readonly property var knownComponentDrawKinds: ["measured", "modeled", "utilization"]
  readonly property int maxRetries: 6
  readonly property var backoffDelays: [500, 1000, 2000, 4000, 8000, 16000]
  readonly property int maxLineBytes: 65536
  readonly property int maxStderrTail: 200
  readonly property int healthySampleThreshold: 10

  property bool expectedStop: false
  property string stopReason: "user"
  property bool errorHandled: false
  property bool restartPending: false
  property int consecutiveFailures: 0
  property int invalidLineCount: 0
  property string stderrTail: ""
  property int lastProcessId: 0
  property int healthySampleCount: 0
  property bool processStarted: false

  readonly property string binaryPath: {
    var p = root.collectorPath
    if (!p) p = String(Qt.resolvedUrl("../bin/omarchy-power-flow") || "")
    if (p.indexOf("file://") === 0) p = p.substring(7)
    try {
      p = decodeURIComponent(p)
    } catch (e) {}
    return p
  }

  function resetFailureBudget() {
    consecutiveFailures = 0
    retrying = false
    permanentFailure = false
    faultText = ""
    healthySampleCount = 0
  }

  function startCollector() {
    if (collector.running) {
      restartPending = true
      return
    }
    if (permanentFailure) resetFailureBudget()
    restartPending = false
    retrying = false
    expectedStop = false
    stopReason = "user"
    errorHandled = false
    processStarted = false
    healthySampleCount = 0
    stderrTail = ""
    collector.running = true
  }

  function stopCollector(reason) {
    if (reason === undefined) reason = "user"
    retryTimer.stop()
    watchdog.stop()
    if (collector.running) {
      expectedStop = true
      stopReason = reason
      lastProcessId = Number(collector.processId) || 0
      collector.running = false
      killTimer.restart()
    }
  }

  function syncRunning() {
    if (root.active) root.startCollector()
    else root.stopCollector("user")
  }

  function scheduleRetry() {
    if (consecutiveFailures >= maxRetries) {
      permanentFailure = true
      retrying = false
      restartPending = false
      faultText = "Collector failed permanently. Retrying on next enable."
      return
    }
    retrying = true
    restartPending = true
    var delay = backoffDelays[Math.min(Math.max(0, consecutiveFailures - 1), backoffDelays.length - 1)]
    retryTimer.interval = delay
    retryTimer.start()
  }

  function markHealthy() {
    healthySampleCount++
    if (healthySampleCount >= healthySampleThreshold) {
      consecutiveFailures = 0
      retrying = false
      permanentFailure = false
      faultText = ""
    }
  }

  function appendStderr(line) {
    var s = String(line || "").trim()
    if (!s) return
    var tail = (stderrTail ? stderrTail + " | " : "") + s
    if (tail.length > maxStderrTail) tail = "…" + tail.slice(-(maxStderrTail - 1))
    stderrTail = tail
  }

  function onCollectorExited(exitCode, exitStatus) {
    killTimer.stop()
    var expected = expectedStop
    var reason = stopReason
    expectedStop = false
    stopReason = "user"
    if (expected) {
      if (reason === "user" && root.active && restartPending)
        Qt.callLater(root.startCollector)

      return
    }
    if (errorHandled) return
    consecutiveFailures++
    if (exitStatus === 1) faultText = "Collector crashed" + (stderrTail ? ": " + stderrTail : "")
    else if (exitCode === 0) faultText = "Collector exited unexpectedly" + (stderrTail ? ": " + stderrTail : "")
    else faultText = "Collector exited with code " + exitCode + (stderrTail ? ": " + stderrTail : "")
    if (root.active) root.scheduleRetry()
    errorHandled = true
  }

  function onCollectorError(error) {
    if (errorHandled) return
    killTimer.stop()
    errorHandled = true
    consecutiveFailures++
    var reason
    if (error === 0) reason = "Failed to start"
    else if (error === 1) reason = "Crashed on launch"
    else reason = "Launch error " + error
    faultText = reason + (stderrTail ? ": " + stderrTail : "")
    stopCollector("failure")
    if (root.active) root.scheduleRetry()
  }

  function killProcess() {
    var pid = Number(collector.processId) || lastProcessId
    if (!pid) return
    if (collector.signal !== undefined && typeof collector.signal === "function") {
      try {
        collector.signal(9)
      } catch (e) {
        killer.kill(pid)
      }
    } else {
      killer.kill(pid)
    }
  }

  function clampInt(v, lo, hi) {
    var n = Math.round(Number(v))
    if (!isFinite(n)) return lo
    return Math.max(lo, Math.min(hi, n))
  }

  function validateTelemetry(obj) {
    if (!obj || typeof obj !== "object" || Array.isArray(obj)) return false
    if (obj.schema_version !== 2) return false
    var src = obj.source
    if (!src || typeof src !== "object") return false
    if (String(src.name || "").trim() === "") return false
    var kind = String(src.total_draw_kind || "")
    if (knownDrawKinds.indexOf(kind) < 0) return false
    if (kind === "none") {
      if (src.total_draw_w !== undefined && src.total_draw_w !== null && !isFinite(Number(src.total_draw_w))) return false
    } else if (!isFinite(Number(src.total_draw_w))) {
      return false
    }
    var batt = src.battery_percentage
    if (batt === undefined || batt === null || !isFinite(Number(batt))) return false
    if (Number(batt) < -1 || Number(batt) > 100) return false
    if (!Array.isArray(obj.components)) return false
    return true
  }

  function normalizeComponents(list) {
    var out = []
    var seen = {}
    for (var i = 0; i < list.length; i++) {
      var c = list[i]
      if (!c || typeof c !== "object") continue
      var id = String(c.id || "")
      if (canonicalIds.indexOf(id) < 0 || seen[id]) continue
      seen[id] = true
      var drawKind = String(c.draw_kind || "measured")
      if (knownComponentDrawKinds.indexOf(drawKind) < 0) drawKind = "measured"
      var drawW = (c.draw_w === undefined || c.draw_w === null) ? null : Number(c.draw_w)
      if (!isFinite(drawW)) drawW = null
      var maxW = (c.max_w === undefined || c.max_w === null) ? null : Number(c.max_w)
      if (!isFinite(maxW) || maxW <= 0) maxW = null
      var norm = {
        "id": id,
        "label": c.label !== undefined ? String(c.label) : id.toUpperCase(),
        "draw_kind": drawKind,
        "draw_source": c.draw_source !== undefined ? String(c.draw_source) : "",
        "draw_w": drawW,
        "max_w": maxW,
        "utilization_percent": clampInt(c.utilization_percent, 0, 100),
        "activity_percent": clampInt(c.activity_percent, 0, 100),
        "uncertainty_percent": clampInt(c.uncertainty_percent, 0, 100),
        "model": c.model
      }
      if (c.top_process && typeof c.top_process === "object") norm.top_process = c.top_process
      out.push(norm)
    }
    return out
  }

  function recordInvalid(reason) {
    invalidLineCount++
    if (invalidLineCount >= 5) {
      stale = true
      faultText = "Invalid telemetry"
    }
    if (!warnTimer.running) {
      console.warn("primo.widgets powerFlow: " + reason)
      warnTimer.start()
    }
  }

  function handleLine(line) {
    if (!line || !line.length) return
    if (line.length > maxLineBytes) {
      recordInvalid("line exceeds " + maxLineBytes + " bytes")
      return
    }
    var parsed
    try {
      parsed = JSON.parse(String(line))
    } catch (e) {
      recordInvalid("failed to parse collector line: " + e)
      return
    }
    if (!root.validateTelemetry(parsed)) {
      recordInvalid("schema validation failed")
      return
    }
    invalidLineCount = 0
    markHealthy()
    stale = false
    if (root.active) watchdog.restart()
    sourceData = parsed.source
    componentsData = root.normalizeComponents(parsed.components)
    dataLoaded = true
  }

  Component.onCompleted: Qt.callLater(root.syncRunning)
  onActiveChanged: Qt.callLater(root.syncRunning)
  onCollectorPathChanged: {
    if (!root.active) return
    root.stopCollector("user")
    restartDebounce.restart()
  }

  Timer {
    id: restartDebounce
    interval: 400
    repeat: false
    onTriggered: root.syncRunning()
  }

  Timer {
    id: retryTimer
    repeat: false
    onTriggered: {
      if (collector.running || !root.active) return
      root.startCollector()
    }
  }

  Timer {
    id: watchdog
    interval: 4000
    repeat: false
    running: root.active && collector.running
    onTriggered: {
      consecutiveFailures++
      faultText = "Collector unresponsive"
      stale = true
      stopCollector("failure")
      if (root.active) root.scheduleRetry()
    }
  }

  Timer {
    id: killTimer
    interval: 2000
    repeat: false
    onTriggered: root.killProcess()
  }

  Timer {
    id: warnTimer
    interval: 5000
    repeat: false
  }

  Process {
    id: collector

    command: [root.binaryPath]
    running: false
    onStarted: {
      console.log("primo.widgets powerFlow collector started: " + root.binaryPath)
      root.processStarted = true
      root.lastProcessId = Number(root.processId) || 0
      root.stderrTail = ""
    }
    onExited: function(code, status) {
      root.onCollectorExited(code, status)
    }
    stdout: SplitParser {
      onRead: function(line) {
        root.handleLine(line)
      }
    }
    stderr: SplitParser {
      onRead: function(line) {
        root.appendStderr(line)
      }
    }
  }

  Connections {
    target: collector
    function onRunningChanged() {
      if (!collector.running && root.active && !root.expectedStop && !root.processStarted)
        root.onCollectorError(0)

    }
  }

  Process {
    id: killer

    function kill(pid) {
      if (!pid) return
      command = ["kill", "-9", String(pid)]
      running = true
    }
    running: false
  }
}
