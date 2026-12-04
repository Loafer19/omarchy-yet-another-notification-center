// Omarchy 4.5+ harness: the real Service.qml and backend against a fake
// Omapager that only writes live.json/history.json/quiet.json the way Omarchy
// does; the fake `omarchy-shell` on PATH (tests/omapager.sh) logs CLI calls
// and writes quiet.json for setDnd. A bar widget plugin gets no service, so
// none is offered. Events come from AH_EVENTS ("ms:verb:arg[:arg]" separated
// by ";"); prints "ARCHIVED <key> <ms>", "DND ...", "CLICK ...". Never
// touches the real daemon.
import QtQuick
import Quickshell
import Quickshell.Io
import "nc" as N

ShellRoot {
  id: h
  property double t0: 0
  property var events: []
  property int next: 0
  property var liveEntries: []
  property var historyEntries: []
  readonly property string dir: String(Quickshell.env("YANC_SRC_DIR") || "")

  function now() { return Math.round(Date.now() - h.t0) }

  function put(row) {
    var out = [], replaced = false
    for (var i = 0; i < h.liveEntries.length; i++) {
      if (h.liveEntries[i].key === row.key) { out.push(row); replaced = true }
      else out.push(h.liveEntries[i])
    }
    if (!replaced) out.push(row)
    h.liveEntries = out
    liveFile.setText(JSON.stringify(h.liveEntries) + "\n")
  }
  function leave(key, reason) {
    var row = null, rest = []
    for (var i = 0; i < h.liveEntries.length; i++) {
      if (h.liveEntries[i].key === key) row = h.liveEntries[i]
      else rest.push(h.liveEntries[i])
    }
    if (!row) return
    h.liveEntries = rest
    var closed = JSON.parse(JSON.stringify(row))
    closed.closed_ts = Date.now() / 1000
    closed.closed_reason = reason
    h.historyEntries = [closed].concat(h.historyEntries)
    liveFile.setText(JSON.stringify(h.liveEntries) + "\n")
    historyFile.setText(JSON.stringify(h.historyEntries) + "\n")
  }

  FileView { id: liveFile; path: h.dir + "/live.json"; atomicWrites: true; printErrors: false }
  FileView { id: historyFile; path: h.dir + "/history.json"; atomicWrites: true; printErrors: false }
  FileView { id: quietFile; path: h.dir + "/quiet.json"; atomicWrites: true; printErrors: false }

  N.Service { id: svc; shell: null; onEntryAdded: function(e) { console.log("ARCHIVED " + e.key + " " + h.now()) } }

  function row(key, summary, urgency) {
    return { key: key, originalId: 1, senderPid: 0, execArgv: "", execActions: "", glyph: "", app: "Test",
             appIcon: "", summary: summary, body: "", rawBody: "", source: "Test", groupKey: "app:test",
             urgency: urgency, expireTimeout: 0, duration: urgency === 2 ? 0 : 8000, ts: Date.now() / 1000 }
  }

  function step() {
    var t = h.now()
    while (h.next < h.events.length && h.events[h.next].t <= t) {
      var e = h.events[h.next++]
      if (e.verb === "add") h.put(h.row(e.a, e.a, Number(e.b || 1)))
      else if (e.verb === "gone") h.leave(e.a, "dismissed")
      else if (e.verb === "dnd") quietFile.setText(JSON.stringify({ dnd: e.a === "on" }))   // toggled elsewhere
      else if (e.verb === "setdnd") svc.setDnd(e.a === "on")                               // toggled in the panel
      else if (e.verb === "probe") console.log("DND svc=" + svc.doNotDisturb + " " + t)
      else if (e.verb === "click") console.log("CLICK " + e.a + " " + typeof svc.invokeLive)   // there is none, on purpose
      else if (e.verb === "end") {
        console.log("END " + t)
        Qt.quit()
      }
    }
  }

  Timer { id: ticker; interval: 5; repeat: true; onTriggered: h.step() }

  Timer {
    interval: 2000; running: true
    onTriggered: {
      console.log("ENGINE " + svc.engine + " args=" + svc.watchArgs.join(","))
      var spec = String(Quickshell.env("AH_EVENTS") || "")
      h.events = spec.split(";").filter(function(s) { return s.length > 0 }).map(function(s) {
        var p = s.split(":")
        return { t: Number(p[0]), verb: p[1], a: p[2], b: p[3] }
      })
      h.t0 = Date.now()
      ticker.start()
    }
  }
}
