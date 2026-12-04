#!/usr/bin/env bash
# Omarchy 4.5+ (Omapager) checks: the real Service.qml and backend in
# Quickshell (offscreen) against fake Omapager files (tests/qml/omapager.qml)
# and a fake `omarchy-shell` on PATH: engine detection from the files,
# archiving from live.json/history.json, Do Not Disturb both ways (quiet.json
# and setDnd), no toast clicks through the CLI (invokeLast), no old history/ folder.
# Temp HOME and store; nothing touches real toasts.
#   tests/omapager.sh [PLUGIN_DIR]   (default: this checkout)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
src=$(cd "${1:-$here/..}" && pwd)
if ! command -v qs >/dev/null 2>&1; then echo "SKIP  omapager (no qs)"; exit 0; fi
if ! command -v inotifywait >/dev/null 2>&1; then echo "SKIP  omapager (no inotifywait)"; exit 0; fi
tmp=$(mktemp -d /tmp/yanc-omapager.XXXXXX)
trap 'pkill -f "inotifywait.*$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
pass=0; fail=0

mkdir -p "$tmp/bin"
cat > "$tmp/bin/omarchy-shell" <<'CLI'
#!/usr/bin/env bash
[[ ${1:-} == notifications ]] || exit 1
printf '%s %s\n' "${2:-}" "${3:-}" >> "$OP_CALLS"
case ${2:-} in
  setDnd) [[ ${3:-} == on ]] && v=true || v=false
          printf '{"dnd":%s}\n' "$v" > "$YANC_SRC_DIR/quiet.json.tmp" && mv -f "$YANC_SRC_DIR/quiet.json.tmp" "$YANC_SRC_DIR/quiet.json"
          echo ok ;;
  invokeLast|dismissAll) echo ok ;;
  probe) echo '{"toasts":0,"expanded":false}' ;;
  *) echo none ;;
esac
CLI
chmod +x "$tmp/bin/omarchy-shell"

st=$tmp/state
mkdir -p "$tmp/cfg" "$st/omarchy/notifications" "$st/omarchy/yoyo.notification-center"
ln -s "$src" "$tmp/cfg/nc"
cp "$here/qml/omapager.qml" "$tmp/cfg/shell.qml"
printf '[]\n' > "$st/omarchy/notifications/live.json"
printf '[]\n' > "$st/omarchy/notifications/history.json"
: > "$tmp/calls"
printf '{"autoHideMs":0}\n' > "$st/omarchy/yoyo.notification-center/settings.json"
events="0:add:S1;800:add:S2;1200:click:S1;1300:click:S2;2500:gone:S1;3000:dnd:on;3500:probe;3600:setdnd:off;4000:probe;5000:end"
out=$(PATH=$tmp/bin:$PATH HOME=$tmp XDG_STATE_HOME=$st YANC_SRC_DIR=$st/omarchy/notifications OP_CALLS=$tmp/calls \
  YANC_STORE=$st/omarchy/yoyo.notification-center AH_EVENTS="$events" \
  QT_QPA_PLATFORM=offscreen timeout 40 qs -p "$tmp/cfg" 2>&1 \
  | sed -n 's/.*\(ENGINE\|ARCHIVED\|DND svc\|CLICK\|END\)\(.*\)/\1\2/p')
printf '%s\n' "$out" | sed 's/^/      /'
archive=$st/omarchy/yoyo.notification-center/archive.jsonl

# ok NAME, right after the check: its exit status decides.
ok() { if (( $? == 0 )); then printf 'PASS  %s\n' "$1"; pass=$((pass + 1)); else printf 'FAIL  %s\n' "$1"; fail=$((fail + 1)); fi; }
[[ $out == *"ENGINE omapager args=watch,omapager"* ]]; ok "engine read from the files"
grep -q "^ARCHIVED S1 " <<< "$out" && grep -q "^ARCHIVED S2 " <<< "$out"; ok "live and closed rows archived"
[[ $(grep -c "^ARCHIVED S1 " <<< "$out") == 1 && $(jq -r .key "$archive" 2>/dev/null | sort | paste -sd" ") == "S1 S2" ]]; ok "one archive row per key"
[[ $(jq -r .oid "$archive" 2>/dev/null | sort -u | paste -sd" ") == "1" ]]; ok "archive rows keep the notification id"
[[ $out == *"CLICK S1 undefined"* && $out == *"CLICK S2 undefined"* ]]; ok "the service has no way to click a toast (neither an older nor the newest one)"
! grep -q "^invokeLast" "$tmp/calls"; ok "invokeLast is never called"
[[ $out == *"DND svc=true 3"* ]]; ok "DND set elsewhere shows"
grep -qx "setDnd off" "$tmp/calls" && [[ $out == *"DND svc=false 4"* ]] && grep -q "\"dnd\":false" "$st/omarchy/notifications/quiet.json"; ok "DND set in the panel goes through setDnd"
[[ ! -e $st/omarchy/notifications/history ]]; ok "no old history/ folder"
! grep -qv "^setDnd " "$tmp/calls"; ok "nothing but setDnd is called"

echo
printf 'RESULT  %d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
