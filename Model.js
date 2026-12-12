.pragma library

// Pure helpers for the ports overlay. No QML types in here, so they can be
// tested with plain node (tests/model.test.js).

function rowKey(row) {
  return row.port + ":" + row.pid
}

// "elapsed" ticks up on every scan, so two scans of an unchanged system
// differ only in that field. Comparing the rest lets the list keep its
// delegates (and scroll position) when nothing visible has changed.
function signature(rows) {
  var out = []
  for (var i = 0; i < rows.length; i++) {
    var r = rows[i]
    out.push([r.port, r.pid, r.addresses.join(","), r.exposed, r.name, r.cmdline, r.uid, r.start, r.kind].join("|"))
  }
  return out.join("\n")
}

function group(row) {
  return row.kind ? "dev" : "other"
}

// Dev servers first, then everything else; ports ascending within each.
function arrange(rows) {
  var sorted = rows.slice().sort(function(a, b) {
    var ga = group(a) === "dev" ? 0 : 1
    var gb = group(b) === "dev" ? 0 : 1
    if (ga !== gb) return ga - gb
    if (a.port !== b.port) return a.port - b.port
    return a.pid - b.pid
  })
  return sorted.map(function(r) {
    var copy = {}
    for (var k in r) copy[k] = r[k]
    copy.key = rowKey(r)
    copy.group = group(r)
    return copy
  })
}

function haystack(row) {
  return [
    row.port, row.pid || "", row.name, row.cmdline, row.kind,
    row.addresses.join(" "),
    row.exposed ? "exposed" : "localhost local",
    row.needsRoot ? "root" : ""
  ].join(" ").toLowerCase()
}

// Every whitespace-separated word has to match somewhere in the row. A
// leading ":" is ignored so ":3000" finds port 3000.
function filter(rows, text) {
  var words = String(text || "").toLowerCase().split(/\s+/).map(function(w) {
    return w.charAt(0) === ":" ? w.slice(1) : w
  }).filter(function(w) { return w.length > 0 })
  if (words.length === 0) return rows
  return rows.filter(function(row) {
    var hay = haystack(row)
    for (var i = 0; i < words.length; i++) if (hay.indexOf(words[i]) < 0) return false
    return true
  })
}

// Where the cursor goes after the list changes: stay on the same process; if
// it has gone, stay at the same place in the list rather than jumping to the top.
function reselect(rows, key, previousIndex) {
  if (rows.length === 0) return 0
  if (key) for (var i = 0; i < rows.length; i++) if (rows[i].key === key) return i
  return Math.max(0, Math.min(previousIndex, rows.length - 1))
}

// formats: { s: "%1s", m: "%1m", h: "%1h %2m", d: "%1d %2h" }
function formatElapsed(seconds, formats) {
  if (seconds < 0 || seconds === undefined || seconds === null) return ""
  var s = Math.floor(seconds)
  if (s < 60) return formats.s.replace("%1", s)
  var m = Math.floor(s / 60)
  if (m < 60) return formats.m.replace("%1", m)
  var h = Math.floor(m / 60)
  if (h < 24) return formats.h.replace("%1", h).replace("%2", m % 60)
  var d = Math.floor(h / 24)
  return formats.d.replace("%1", d).replace("%2", h % 24)
}

// What a row shows as its address: collapse the usual dual-stack pair.
function bindLabel(row) {
  var a = row.addresses
  if (a.length === 0) return ""
  var wild = a.filter(function(x) { return x === "0.0.0.0" || x === "::" })
  if (wild.length === a.length) return a.length > 1 ? "0.0.0.0 + ::" : a[0]
  var loop = a.filter(function(x) { return x === "::1" || x.indexOf("127.") === 0 })
  if (loop.length === a.length) return a.length > 1 ? loop[0] + " + ::1" : a[0]
  return a.join(" ")
}

function isRootish(row) {
  return row.uid === 0
}
