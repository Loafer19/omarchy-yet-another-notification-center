import QtQuick
import Quickshell.Io

// The backend watcher (`backend.sh watch [ENGINE]`): every stdout line is a
// newly archived entry. Restarted 5 s after it dies; restart() switches it
// to a new command (engine) at once.
Item {
  id: watcher
  visible: false

  property var command: []
  property bool ready: false       // the engine is known
  property bool switching: false

  signal line(string text)

  // Starts once ready (the engine is known); stops when no longer (the bus
  // watcher with pictures turned off).
  // Later, so command (bound to the same engine) is updated first.
  onReadyChanged: {
    if (watcher.ready) Qt.callLater(watcher.begin)
    else if (!watcher.ready && proc.running) { watcher.switching = false; proc.running = false }
  }

  function begin() { if (watcher.ready && !proc.running) proc.running = true }

  function restart() {
    if (!watcher.ready) return
    if (proc.running) {
      watcher.switching = true
      proc.running = false
      return
    }
    proc.running = true
  }

  Process {
    id: proc
    command: watcher.command
    running: false
    stdout: SplitParser {
      onRead: function(line) { watcher.line(line) }
    }
    onExited: {
      if (watcher.switching) {
        watcher.switching = false
        proc.running = true
        return
      }
      again.restart()
    }
  }

  Timer {
    id: again
    interval: 5000
    onTriggered: if (!proc.running && watcher.ready) proc.running = true
  }
}
