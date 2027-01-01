import QtQuick
import Quickshell
import Quickshell.Io
import "Model.js" as Model
import "service"

Item {
  id: root
  width: 0
  height: 0
  visible: false

  property var shell: null
  property var manifest: null
  property var pluginRegistry: null
  property var barWidgetRegistry: null
  property string omarchyPath: ""

  property alias cfg: settingsSync.cfg
  property var entries: []
  property var trashEntries: []
  property var apps: []
  property double lastSeen: 0
  property bool loaded: false
  property bool doNotDisturb: false

  // Which Omarchy notification engine is running: "legacy" (4.0.x,
  // notifications.json) or "omapager" (4.5+, live.json/history.json), as
  // `backend.sh engine` reads the files; "auto" when that failed (the
  // watcher then decides). "" until known; the watcher starts once it is.
  // A bar widget plugin gets no notification service on 4.5+ (only full-bar
  // plugins do), so nothing here asks for one.
  property string engine: ""

  readonly property alias dndSettingsPath: dndFile.path
  readonly property int unread: Model.unreadCount(entries, lastSeen)

  readonly property string storeDir: {
    var custom = Quickshell.env("YANC_STORE")
    if (custom) return custom
    var state = Quickshell.env("XDG_STATE_HOME")
    return (state ? state : Quickshell.env("HOME") + "/.local/state") + "/omarchy/yoyo.notification-center"
  }
  // Omapager's files (live.json, history.json, quiet.json).
  readonly property string sourceDir: {
    var custom = Quickshell.env("YANC_SRC_DIR")
    if (custom) return custom
    var state = Quickshell.env("XDG_STATE_HOME")
    return (state ? state : Quickshell.env("HOME") + "/.local/state") + "/omarchy/notifications"
  }

  // --- Omarchy 4.5+: the toasts on screen (live.json) ------------------------
  readonly property alias liveRows: liveFile.rows

  LiveFile {
    id: liveFile
    path: root.sourceDir + "/live.json"
    active: root.engine === "omapager"
  }

  // Pictures straight off the session bus (`backend.sh bus`): Omapager
  // keeps none in its files. Each saved picture that already has its row
  // comes back as the patched row.
  Watcher {
    id: busWatcher
    command: root.storeCommand(["bus"])
    ready: root.engine === "omapager" && (root.cfg || {}).showPreview !== false
    onLine: function(text) { root.patch(text) }
  }

  function patch(text) {
    var next = Model.patchLine(root.entries, text)
    if (next) { root.entries = next; root.entriesReset() }
  }

  readonly property string script:
    Qt.resolvedUrl("scripts/backend.sh").toString().replace(/^file:\/\//, "")

  signal entryAdded(var entry)
  signal entriesReset()
  signal trashReset()
  signal settingsChanged()
  // A store/helper call failed. message is user-facing ("Couldn't …: why").
  signal actionFailed(string action, string message)
  readonly property alias lastError: runner.lastError
  property string loadError: ""

  // Run one checked command (ActionRunner): failures are logged and raised
  // through actionFailed; done(res) always runs with { ok, error, data }.
  // input, if given, goes to the command's stdin (keep user text out of argv).
  function run(action, command, done, input) { runner.run(action, command, done, input) }
  function reportFailure(action, error) { runner.reportFailure(action, error) }

  ActionRunner {
    id: runner
    onFailed: function(action, message) { root.actionFailed(action, message) }
  }

  // A list read that does not return an array is an error, not "empty".
  // Reported once per distinct message so the 15 s poll does not spam.
  function noteLoad(text) {
    var data = null
    try { data = JSON.parse(text) } catch (e) {}
    if (Array.isArray(data)) {
      root.loadError = ""
      return data
    }
    var why = data && data.error ? String(data.error) : (Model.lastLine(text) || "no output")
    if (root.loadError !== why) {
      root.loadError = why
      root.reportFailure("load", why)
    }
    return null
  }

  function storeCommand(args) {
    return ["bash", root.script].concat(args)
  }

  // Which engine the files say. Asked again on the 15 s poll while they say
  // legacy: Omapager writes nothing before its first notification.
  function refreshEngine() {
    if (root.engine === "omapager") return
    engineProc.start(root.storeCommand(["engine"]))
  }

  ListReader {
    id: engineProc
    queue: false
    onOutput: function(text) {
      var found = Model.engineFromLine(text)
      if (!found) {
        if (!root.engine) root.engine = "auto"
        return
      }
      if (found === root.engine) return
      var was = root.engine
      root.engine = found
      // The first engine starts the watcher (Watcher.ready); a change restarts it.
      if (was) root.startWatch()
    }
  }

  readonly property var watchArgs: root.engine === "legacy" || root.engine === ""
    ? ["watch"] : ["watch", root.engine]

  // (Re)start the backend watcher for the current engine.
  function startWatch() { watcher.restart() }

  Watcher {
    id: watcher
    command: root.storeCommand(root.watchArgs)
    ready: root.engine !== ""
    onLine: function(text) { root.absorb(text) }
  }

  // Do Not Disturb: shown from Omarchy's file (DndFile), set through
  // `omarchy-shell notifications setDnd`.
  DndFile {
    id: dndFile
    engine: root.engine
    onStored: function(on) { root.doNotDisturb = on }
  }

  function setDnd(on) {
    var want = on === true
    if (root.doNotDisturb === want) return
    root.doNotDisturb = want
    root.run("dnd", ["omarchy-shell", "notifications", "setDnd", want ? "on" : "off"], function(res) {
      // Roll back; the FileView re-syncs from the file anyway.
      if (!res.ok) dndFile.read()
      if (!res.ok && root.doNotDisturb === want) root.doNotDisturb = !want
    })
  }

  function toggleDnd() {
    root.setDnd(!root.doNotDisturb)
  }

  function load() {
    root.startList()
    root.startTrash()
    root.startApps()
  }

  function startList() {
    listProc.start(root.storeCommand(["list", String(Model.clampNamed("displayLimit", root.cfg.displayLimit))]))
  }

  function startTrash() { trashProc.start(root.storeCommand(["trash-list", "200"])) }
  function startApps() { appsProc.start(root.storeCommand(["apps"])) }

  function loadSettings() { settingsSync.load() }
  function setSetting(key, value) { settingsSync.set(key, value) }
  function setAppSound(app, sound) { settingsSync.setAppSound(app, sound) }

  SettingsSync {
    id: settingsSync
    command: root.storeCommand
    run: root.run
    onChanged: root.settingsChanged()
    onAutoHideChanged: root.scheduleAutoHide()
    onLimitsSaved: root.run("prune", root.storeCommand(["prune"]), function() { root.load() })
  }
  function readSeen() { seenProc.start(root.storeCommand(["seen"])) }

  function markSeen() {
    var stamp = Date.now()
    root.lastSeen = stamp
    root.run("seen", root.storeCommand(["seen", String(stamp)]))
  }

  function dismiss(key) {
    if (!Model.isSafeKey(key)) return
    var next = []
    for (var i = 0; i < entries.length; i++)
      if (entries[i].key !== key) next.push(entries[i])
    entries = next
    entriesReset()
    // Reload either way: on failure that brings the row back.
    root.run("dismiss", root.storeCommand(["dismiss", String(key)]), function() { root.load() })
  }

  // Several rows at once (a History stack): one dismiss after another, then
  // one reload.
  function dismissMany(keys) {
    var list = []
    for (var i = 0; i < (keys || []).length; i++) if (Model.isSafeKey(keys[i])) list.push(String(keys[i]))
    if (!list.length) return
    var gone = {}
    for (i = 0; i < list.length; i++) gone[list[i]] = true
    entries = entries.filter(function(e) { return !gone[e.key] })
    entriesReset()
    var step = function(n) {
      if (n >= list.length) { root.load(); return }
      root.run("dismiss", root.storeCommand(["dismiss", list[n]]), function() { step(n + 1) })
    }
    step(0)
  }

  function restore(key) {
    if (!Model.isSafeKey(key)) return
    root.run("restore", root.storeCommand(["restore", String(key)]), function() { root.load() })
  }

  function purge(key) {
    if (!Model.isSafeKey(key)) return
    root.run("purge", root.storeCommand(["purge", String(key)]), function() { root.load() })
  }

  function clearAll() {
    // Optimistic clear of History; backend moves rows into Trash, so the
    // follow-up reload refreshes both lists (and undoes the optimistic clear
    // if the store refused).
    entries = []
    entriesReset()
    root.run("clear", root.storeCommand(["clear"]), function() { root.load() })
  }

  // Filtered History: only these notifications go to Trash, in one write.
  function clearMatching(keys) {
    var list = []
    for (var i = 0; i < (keys || []).length; i++)
      if (Model.isSafeKey(keys[i])) list.push(String(keys[i]))
    if (!list.length) return
    var gone = {}
    for (i = 0; i < list.length; i++) gone[list[i]] = true
    entries = entries.filter(function(e) { return !gone[String(e.key)] })
    entriesReset()
    root.run("clear", root.storeCommand(["clear", "--selected"]), function() { root.load() }, JSON.stringify(list))
  }

  function emptyTrash() {
    trashEntries = []
    trashReset()
    root.run("empty-trash", root.storeCommand(["empty-trash"]), function() { root.load() })
  }

  function playSound(id) {
    var sound = Model.canonicalSound(id)
    if (!sound || sound === "mute" || sound === "inherit") return
    root.run("play-sound", root.storeCommand(["play-sound", sound]))
  }

  function absorb(line) {
    var res = Model.absorbLine(entries, line, root.cfg.displayLimit)
    if (!res) return
    entries = res.entries
    entryAdded(res.entry)
    maybePlay(res.entry)
    root.scheduleAutoHide()
  }

  function maybePlay(entry) {
    var cfg = root.cfg || {}
    if (cfg.soundEnabled === false) return
    if (cfg.muteSoundWhenDnd !== false && root.doNotDisturb) return
    root.playSound(Model.soundFor(entry, cfg))
  }

  function hideAllToasts() { autoHide.hideAll() }
  function scheduleAutoHide() { autoHide.schedule() }
  function noteToasts() { autoHide.note() }

  AutoHide {
    id: autoHide
    engine: root.engine
    autoHideMs: Number(root.cfg.autoHideMs || 0)
    liveRows: liveFile.rows
    probe: root.deckHeld
    onDismissAll: root.run("dismiss-toasts", ["omarchy-shell", "notifications", "dismissAll"])
  }

  // done(held): whether Omapager's deck is expanded (pointer or keyboard on
  // it), so auto-hide waits. Unknown counts as not held.
  function deckHeld(done) {
    root.run("probe-toasts", ["omarchy-shell", "notifications", "probe"], function(res) {
      done(res.ok && !!res.data && res.data.expanded === true)
    })
  }

  Timer {
    interval: 15000
    running: true
    repeat: true
    onTriggered: {
      root.load()
      root.refreshEngine()
    }
  }

  Timer {
    interval: 400
    running: true
    repeat: true
    onTriggered: root.noteToasts()
  }

  ListReader {
    id: listProc
    onRerun: root.startList()
    onOutput: function(text) {
      var data = root.noteLoad(text)
      if (!data) return
      root.loaded = true
      root.entries = data
      root.entriesReset()
    }
  }

  ListReader {
    id: trashProc
    onRerun: root.startTrash()
    onOutput: function(text) {
      var data = root.noteLoad(text)
      if (!data) return
      root.trashEntries = data
      root.trashReset()
    }
  }

  ListReader {
    id: appsProc
    onRerun: root.startApps()
    onOutput: function(text) {
      var data
      try { data = JSON.parse(text) } catch (e) { return }
      if (Array.isArray(data)) root.apps = data
    }
  }

  ListReader {
    id: seenProc
    queue: false
    onOutput: function(text) {
      try {
        var data = JSON.parse(text)
        if (data.ok === true) root.lastSeen = Number(data.seen) || 0
      } catch (e) {}
    }
  }

  // The plugin's one IPC target (`qs ipc call yoyo.notification-center
  // toggle`). Here, not in BarWidget.qml: the bar builds a widget per monitor,
  // and every extra handler for the target is "registered but will not be
  // used". Calls go through the shell, which opens the bar's panel on the
  // focused monitor (as `omarchy-shell shell toggle yoyo.notification-center`).
  readonly property string pluginId: "yoyo.notification-center"
  function host() {
    var s = root.shell
    return s && typeof s.summon === "function" && typeof s.hide === "function"
      && typeof s.toggle === "function" ? s : null
  }

  IpcHandler {
    target: "yoyo.notification-center"

    function open(): void { var s = root.host(); if (s) s.summon(root.pluginId, "") }
    function close(): void { var s = root.host(); if (s) s.hide(root.pluginId) }
    function show(): void { var s = root.host(); if (s) s.summon(root.pluginId, "") }
    function hide(): void { var s = root.host(); if (s) s.hide(root.pluginId) }
    function toggle(): void { var s = root.host(); if (s) s.toggle(root.pluginId, "") }
  }

  Component.onCompleted: {
    root.refreshEngine()
    dndFile.read()
    loadSettings()
    readSeen()
    load()
  }
}
