#!/usr/bin/env bash
# Render the marketplace/README previews offscreen with made-up data:
#   tools/render-previews.sh [OUT_DIR]      (default: the repo root)
# Runs the real Service.qml and Panel.qml in Quickshell (QT_QPA_PLATFORM=
# offscreen) on a throwaway XDG_STATE_HOME filled by tests/preview/fixture.sh
# with invented notifications, so nothing from this machine ends up in the
# images and the real history is never read. Needs qs, jq, magick and the
# Omarchy shell (Commons, Ui); skips cleanly without them. Colors follow the
# active Omarchy theme.
# tmp, cfg and out are shared with vendor/yoyo-ui/preview/lib.sh.
# shellcheck disable=SC2154
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
out=$(mkdir -p "${1:-$root}" && cd "${1:-$root}" && pwd)
# Skip checks, the config dir (Omarchy's Commons and Ui, the KeyboardPanel stub,
# a copy of this plugin) and the offscreen qs run come from the vendored
# yoyo-ui preview kit (vendor/yoyo-ui/preview/lib.sh); the fixture, the
# watcher cleanup and the images are ours.
# shellcheck source=/dev/null
source "$root/vendor/yoyo-ui/preview/lib.sh"
yoyo_preview_init nc jq magick
# The service starts a store watcher (inotifywait) that outlives qs; stop
# everything still running from the temp dir before the next render.
reap() {
  pkill -f -- "$tmp/" 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f -- "$tmp/" >/dev/null || return 0; sleep 0.2; done
  pkill -9 -f -- "$tmp/" 2>/dev/null || true
}
trap 'reap; rm -rf "$tmp"' EXIT
yoyo_preview_stage "$root" --exclude='./docs'
cp "$root/tests/preview/shell.qml" "$cfg/shell.qml"
st=$tmp/state
mkdir -p "$out/docs"

render() { # render FILE ENTRY [VAR=VALUE ...]
  local rc=0
  rm -rf "$st"; bash "$root/tests/preview/fixture.sh" "$st"
  yoyo_preview_render "$@" XDG_STATE_HOME="$st" YANC_SRC_DIR="$st/omarchy/notifications" \
    YANC_STORE="$st/omarchy/yoyo.notification-center" || rc=$?
  reap
  return "$rc"
}
render preview.png shell.qml PREVIEW_TAB=history
render docs/trash.png shell.qml PREVIEW_TAB=trash
render docs/settings.png shell.qml PREVIEW_TAB=settings
