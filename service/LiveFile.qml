import QtQuick
import Quickshell.Io
import "../Model.js" as Model

// Omarchy 4.5+ (Omapager): the toasts on screen, as live.json has them
// (Model.liveRows: oldest first, keyed). Omapager writes the file 250 ms
// after a change; a bar widget plugin cannot reach the service itself.
Item {
  id: live
  visible: false

  property string path: ""
  property bool active: false
  readonly property var rows: live.active ? live.parsed : []
  property var parsed: []

  function read() { live.parsed = Model.liveRows(file.text()) }

  FileView {
    id: file
    path: live.active ? live.path : ""
    watchChanges: true
    printErrors: false
    preload: true
    onLoaded: live.read()
    onLoadFailed: live.parsed = []
    onFileChanged: file.reload()
  }
}
