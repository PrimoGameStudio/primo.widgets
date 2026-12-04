.pragma library

// Adapted from Omasticky (io.github.huligabuliga.omasticky) by Jonas Clausen,
// MIT licensed. Screen helpers now take the configured output list so notes
// never step onto an output PrimoWidgets isn't drawing on.

// Qt renders `- [ ]` task items, but only as static glyphs. Swapping them for
// links that carry their own source line number makes them clickable without
// hit-testing the rendered document back to the markdown source.

var TASK = /^(\s*(?:[-*+]|\d+[.)])\s+)\[([ xX])\]/

function renderMarkdown(src) {
  var lines = String(src).split("\n")
  for (var i = 0; i < lines.length; i++) {
    var m = lines[i].match(TASK)
    if (!m) continue
    var box = m[2] === " " ? "☐" : "☑"
    lines[i] = m[1] + "[" + box + "](toggle:" + i + ")" + lines[i].slice(m[0].length)
  }
  return lines.join("\n")
}

// ---------------------------------------------------------------- screens
//
// Note positions are stored per screen, local to that screen's usable area.
// The bar reserves the same strip on every output, so that inset cancels out
// of a screen-to-screen conversion and only the origins matter.

function screenDistance(s, gx, gy, insetW, insetH) {
  var dx = Math.max(s.x - gx, 0, gx - (s.x + s.width - insetW))
  var dy = Math.max(s.y - gy, 0, gy - (s.y + s.height - insetH))
  return dx * dx + dy * dy
}

function screenFor(screens, name) {
  for (var i = 0; i < screens.length; i++) {
    if (screens[i].name === String(name)) return screens[i]
  }
  return screens.length > 0 ? screens[0] : null
}

// Which screen a note dropped at (gx, gy) belongs to: the one under the
// pointer, or the nearest if the pointer is not over any. The bands do not
// cover the desktop, so "nearest" rather than null keeps a drop in a gap from
// being sent back to the monitor it came from.
function screenForDrop(screens, gx, gy, insetW, insetH) {
  for (var i = 0; i < screens.length; i++) {
    var s = screens[i]
    if (gx >= s.x && gx < s.x + s.width - insetW
      && gy >= s.y && gy < s.y + s.height - insetH) return s
  }
  var ordered = orderedScreens(screens)
  var best = null
  var bestDistance = Infinity
  for (var j = 0; j < ordered.length; j++) {
    var d = screenDistance(ordered[j], gx, gy, insetW, insetH)
    if (d < bestDistance) {
      bestDistance = d
      best = ordered[j]
    }
  }
  return best
}

function bounds(screens) {
  if (!screens.length) return { x1: 0, y1: 0, x2: 0, y2: 0 }
  var b = { x1: Infinity, y1: Infinity, x2: -Infinity, y2: -Infinity }
  for (var i = 0; i < screens.length; i++) {
    var s = screens[i]
    b.x1 = Math.min(b.x1, s.x)
    b.y1 = Math.min(b.y1, s.y)
    b.x2 = Math.max(b.x2, s.x + s.width)
    b.y2 = Math.max(b.y2, s.y + s.height)
  }
  return b
}

// Left to right, then top to bottom, so `◀` / `▶` step the way the glyphs
// promise even on an L-shaped or stacked layout (Quickshell hands screens
// over in connector order, which says nothing about where they sit).
function orderedScreens(screens) {
  return screens.slice().sort(function (a, b) { return (a.x - b.x) || (a.y - b.y) })
}

function adjacentScreen(screens, from, dir) {
  if (!from) return null
  var list = orderedScreens(screens)
  for (var i = 0; i < list.length; i++) {
    if (list[i].name === from.name) return list[i + dir] || null
  }
  return null
}

function clampOnto(x, y, w, h, usableW, usableH) {
  return {
    x: Math.max(0, Math.min(x, Math.max(0, usableW - w))),
    y: Math.max(0, Math.min(y, Math.max(0, usableH - h)))
  }
}

function relocate(lx, ly, w, h, from, to) {
  return clampOnto(lx + from.x - to.x, ly + from.y - to.y, w, h, to.usableW, to.usableH)
}

function toggleTask(src, lineIndex) {
  var lines = String(src).split("\n")
  if (!(lineIndex >= 0) || lineIndex >= lines.length) return String(src)
  var m = lines[lineIndex].match(TASK)
  if (!m) return String(src)
  lines[lineIndex] = m[1] + "[" + (m[2] === " " ? "x" : " ") + "]" + lines[lineIndex].slice(m[0].length)
  return lines.join("\n")
}
