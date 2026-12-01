// Live auto-hide harness: the real Service.qml against a fake Omapager
// (Omarchy 4.5+): the toasts on screen are written to live.json as Omapager
// does, and the fake `omarchy-shell` on PATH (tests/autohide.sh) logs every
// CLI call to $AH_DIR/calls, which this reads back. Events come from
// AH_EVENTS ("ms:verb:arg[:arg]" separated by ";"); every toast that leaves
// is printed as "HIDE <id> <ms> dismiss". Never touches the real daemon.
import QtQuick
import Quickshell
import Quickshell.Io
import "nc" as N

ShellRoot {
  id: h
  property double t0: 0
  property var events: []
  property int next: 0
  property var live: []
  property int handled: 0
  readonly property string dir: String(Quickshell.env("AH_DIR"))

  function now() { return Math.round(Date.now() - h.t0) }
  function find(id) {
    for (var i = 0; i < h.live.length; i++) if (h.live[i].key === id) return i
    return -1
  }
  function save() { liveOut.setText(JSON.stringify(h.live)) }
  function put(id, urgency) {
    var rows = h.live.slice(), i = find(id)
    var row = { key: id, originalId: 1, app: "Test", summary: id, body: "", urgency: urgency, ts: Date.now() / 1000 }
    if (i >= 0) rows[i] = row
    else rows.push(row)
    h.live = rows
    h.save()
  }

  FileView { id: liveOut; path: h.dir + "/src/live.json"; atomicWrites: true; printErrors: false }
  FileView { id: expandedOut; path: h.dir + "/expanded"; atomicWrites: true; printErrors: false }

  FileView {
    id: calls
    path: h.dir + "/calls"
    watchChanges: true
    printErrors: false
    onFileChanged: calls.reload()
    onLoaded: {
      var lines = String(calls.text()).split("\n").filter(function(s) { return s.length > 0 })
      for (; h.handled < lines.length; h.handled++) {
        if (lines[h.handled].indexOf("dismissAll") !== 0) continue
        for (var i = 0; i < h.live.length; i++) console.log("HIDE " + h.live[i].key + " " + h.now() + " dismiss")
        h.live = []
        h.save()
      }
    }
  }

  N.Service { id: svc; shell: null }

  function step() {
    var t = h.now()
    while (h.next < h.events.length && h.events[h.next].t <= t) {
      var e = h.events[h.next++]
      var i
      if (e.verb === "add" || e.verb === "update") h.put(e.a, Number(e.b || 1))
      else if (e.verb === "gone") {     // Omapager's own expiry
        i = find(e.a)
        if (i >= 0) { var rows = h.live.slice(); rows.splice(i, 1); h.live = rows; h.save() }
      }
      else if (e.verb === "expand") expandedOut.setText(e.a === "on" ? "true" : "false")
      else if (e.verb === "set") svc.setSetting("autoHideMs", Number(e.a))
      else if (e.verb === "end") {
        var left = []
        for (i = 0; i < h.live.length; i++) left.push(h.live[i].key)
        console.log("END " + t + " left=" + left.join(","))
        Qt.quit()
      }
    }
  }

  Timer { id: ticker; interval: 5; repeat: true; onTriggered: h.step() }

  Timer {
    // Give the service time to read settings.json and the engine, then start.
    interval: 2000; running: true
    onTriggered: {
      console.log("CFG autoHideMs=" + svc.cfg.autoHideMs + " engine=" + svc.engine)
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
