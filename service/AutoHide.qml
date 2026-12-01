import QtQuick
import "../Model.js" as Model

// Auto-hide (autoHideMs > 0). A bar widget plugin cannot reach Omarchy's
// notification service, so toasts go through `omarchy-shell notifications`:
// - omapager (4.5+): every toast in live.json gets a clock that starts when
//   it appears or changes (Model.autoHidePlan), critical included. Once all
//   of them ran out the deck is dismissed at once, unless it is expanded
//   (pointer or keyboard on it), then it waits. The CLI only closes one toast
//   by its text, so one toast is never closed on its own: that would put
//   notification text on a command line;
// - legacy (4.0) and unknown: everything goes autoHideMs after the newest
//   notification.
Item {
  id: hide
  visible: false

  property string engine: ""
  property real autoHideMs: 0
  // omapager: live.json rows (LiveFile).
  property var liveRows: []
  // function(done(held)) -> whether the deck is expanded right now.
  property var probe: null

  signal dismissAll()

  property var toastSeen: ({})
  property double lastClose: 0
  property bool asking: false
  property double heldUntil: 0

  function perToast() { return hide.engine === "omapager" }

  // A notification arrived or the setting changed.
  function schedule() {
    if (hide.perToast()) {
      hide.note()
      return
    }
    if (hide.autoHideMs <= 0) {
      hideTimer.stop()
      return
    }
    hideTimer.interval = hide.autoHideMs
    hideTimer.restart()
  }

  // omapager: check the clocks (on every live.json change and the poll).
  function note() {
    if (!hide.perToast()) return
    var live = Model.liveToasts(hide.liveRows)
    var ids = []
    for (var i = 0; i < live.length; i++) ids.push(live[i].id)
    var p = Model.autoHidePlan(hide.autoHideMs, ids, hide.toastSeen, Date.now())
    hide.toastSeen = p.seen
    if (live.length > 0 && p.expire.length === live.length) hide.wake(hide.close())
    else hide.wake(p.next)
  }

  // Dismiss the deck unless it is held; ms until note() should look again
  // (-1: the probe's answer or live.json will).
  function close() {
    var now = Date.now()
    if (now < hide.heldUntil) return hide.heldUntil - now + 10
    // live.json follows 250 ms later; don't ask twice meanwhile.
    if (hide.asking) return -1
    if (now - hide.lastClose < 1500) return hide.lastClose + 1500 - now + 10
    if (typeof hide.probe !== "function") {
      hide.lastClose = now
      hide.dismissAll()
      return -1
    }
    hide.asking = true
    hide.probe(function(held) {
      hide.asking = false
      if (held) {
        // Ask again in a second, not on every poll.
        hide.heldUntil = Date.now() + 1000
        hide.wake(1010)
        return
      }
      hide.lastClose = Date.now()
      hide.dismissAll()
    })
    return -1
  }

  // Run note() again at the next deadline (ms from now), if any.
  function wake(next) {
    if (next >= 0) {
      hideTimer.interval = Math.max(10, Math.ceil(next))
      hideTimer.restart()
    } else {
      hideTimer.stop()
    }
  }

  // Every toast at once.
  function hideAll() { hide.dismissAll() }

  onLiveRowsChanged: Qt.callLater(hide.note)

  Timer {
    id: hideTimer
    repeat: false
    onTriggered: {
      if (hide.perToast()) hide.note()
      else hide.hideAll()
    }
  }
}
