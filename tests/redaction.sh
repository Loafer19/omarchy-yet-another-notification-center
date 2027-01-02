#!/usr/bin/env bash
# Pictures are never written to the persistent store before redaction is
# decided (marketplace review of 1.8.0, Medium). Bus pictures and `capture`
# pictures whose row is not archived yet wait in the hold folder on tmpfs;
# only an archived row that is not redacted gets its picture copied into
# images/. Checks: a bus picture whose row is never archived, a row archived
# after the picture (plain and redacted), a redacted row archived before the
# picture, `capture` before ingest, the helper killed with SIGKILL, leftovers
# of an older version in captures/, and no tmpfs at all.
# A private D-Bus with a small Python notification server; temp store only.
#   tests/redaction.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
src=$(cd "$here/.." && pwd)
for tool in gdbus dbus-run-session busctl dbus-send magick jq file python3; do
  command -v "$tool" >/dev/null 2>&1 || { echo "SKIP  redaction (no $tool)"; exit 0; }
done
python3 -c 'import gi; gi.require_version("Gio", "2.0")' 2>/dev/null || { echo "SKIP  redaction (no python3 gi)"; exit 0; }
tmp=$(mktemp -d /tmp/yanc-redaction.XXXXXX)
trap 'pkill -f "$tmp" 2>/dev/null; cp "$tmp/out" /tmp/nc-red-out 2>/dev/null; cp "$tmp/bus.log" /tmp/nc-red-bus 2>/dev/null; rm -rf "$tmp"' EXIT
pass=0; fail=0
ok() { printf 'PASS  %s\n' "$1"; pass=$((pass + 1)); }
no() { printf 'FAIL  %s\n      %s\n' "$1" "${2:-}"; fail=$((fail + 1)); }
expect() { if [[ $2 == "$3" ]]; then ok "$1"; else no "$1" "got: $2 | want: $3"; fi; }

store=$tmp/store
srcd=$tmp/state/omarchy/notifications
mkdir -p "$store" "$srcd" "$tmp/home"
printf '[]\n' > "$srcd/live.json"
printf '[]\n' > "$srcd/history.json"
export HOME=$tmp/home XDG_STATE_HOME=$tmp/state YANC_STORE=$store YANC_SRC_DIR=$srcd
B() { bash "$src/scripts/backend.sh" "$@"; }
hold=$(YANC_STORE=$store bash -c '. "$1/scripts/lib/common.sh"; printf "%s" "$hold"' _ "$src")
if [[ -z $hold || $(stat -f -c %T -- "$hold") != tmpfs ]]; then echo "SKIP  redaction (no tmpfs hold)"; exit 0; fi
rm -rf -- "$hold"
files_in() { find "$1" -type f 2>/dev/null | wc -l; }

cat > "$tmp/bus.conf" <<CONF
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:path=$tmp/bus</listen>
  <auth>EXTERNAL</auth>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
CONF
cat > "$tmp/server.py" <<'PYEOF'
import gi
gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib
XML = """<node><interface name="org.freedesktop.Notifications">
<method name="Notify"><arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="as" direction="in"/><arg type="a{sv}" direction="in"/><arg type="i" direction="in"/><arg type="u" direction="out"/></method>
</interface></node>"""
n = [100]
def call(conn, sender, path, iface, method, params, inv):
    n[0] += 1
    inv.return_value(GLib.Variant("(u)", (n[0],)))
def acquired(conn, name):
    conn.register_object("/org/freedesktop/Notifications", Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0], call, None, None)
Gio.bus_own_name(Gio.BusType.SESSION, "org.freedesktop.Notifications", Gio.BusNameOwnerFlags.NONE, acquired, None, None)
GLib.MainLoop().run()
PYEOF

cat > "$tmp/inner.sh" <<'INNER'
set -u
tmp=$1 src=$2 hold=$3
B() { bash "$src/scripts/backend.sh" "$@"; }
store=$tmp/store srcd=$tmp/state/omarchy/notifications
python3 "$tmp/server.py" &
for _ in $(seq 1 50); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.GetNameOwner string:org.freedesktop.Notifications >/dev/null 2>&1 && break; sleep 0.1; done
# Leftovers of an older version: a bus picture and its scratch dir in the store.
mkdir -p "$store/captures/bus" "$store/captures/.bus.OLD"
printf 'old' > "$store/captures/bus/7-1.png"; printf 'old' > "$store/captures/.bus.OLD/1.hex"
B bus > "$tmp/bus.log" 2>&1 &
buspid=$!
sleep 1.5
n=100
px=$(printf 'byte 0xff, byte 0x00, byte 0x00, byte 0xff, %.0s' 1 2 3 4; printf 'byte 0x00, byte 0x00, byte 0xff, byte 0xff, %.0s' 1 2 3 4)
pic="{'image-data': <(4, 2, 16, true, 8, 4, [${px%, }])>}"
notify() { # notify SUMMARY -> id (the server answers 101, 102, ...)
  gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications \
    --method org.freedesktop.Notifications.Notify test 0 "" "$1" "body" '[]' "$pic" 0 \
    | sed -n 's/^(uint32 \([0-9]*\),)$/\1/p'
}
row() { # row KEY OID SUMMARY BODY -> one omapager row, now
  jq -nc --arg k "$1" --argjson o "$2" --arg s "$3" --arg b "$4" --argjson t "$(date +%s)" \
    '{key:$k,originalId:$o,app:"test",summary:$s,body:(if $b == "b" then "body" else $b end),ts:$t}'
}
now_ms() { echo "$(( $(date +%s) * 1000 ))"; }

echo "== bus picture, no matching archive row"
id=$(notify Never); sleep 1.5
echo "never_store=$(find "$store" -type f \( -name '*.png' -o -name '*.hex' \) | wc -l)"
echo "never_hold=$(find "$hold/bus" -type f -name "$id-*.png" | wc -l)"
echo "old_left=$(find "$store/captures" -mindepth 1 | wc -l)"
B sync omapager > /dev/null 2>&1
echo "never_after_sync=$(find "$store" -type f -name '*.png' | wc -l)"

echo "== bus picture, row archived later"
id=$(notify Later); sleep 1.5
echo "later_before=$(find "$store" -type f -name '*.png' | wc -l) $(find "$hold/bus" -type f -name "$id-*.png" | wc -l)"
jq -s '.' <<< "$(row later "$id" Later b)" > "$srcd/history.json"
B sync omapager > /dev/null 2>&1
echo "later_image=$(jq -r 'select(.key == "later") | .image' "$store/archive.jsonl")"
echo "later_hold=$(find "$hold/bus" -type f -name "$id-*.png" | wc -l)"

echo "== bus picture, redacted row archived later"
id=$(notify Secret); sleep 1.5
jq -s '.' <<< "$(row later later Later b)
$(row secret "$id" 'Verification notification' '[redacted]')" > "$srcd/history.json"
B sync omapager > /dev/null 2>&1
echo "secret_image=$(jq -r 'select(.key == "secret") | "row " + .image' "$store/archive.jsonl")"
echo "secret_files=$(find "$store" -type f -name 'secret*' | wc -l) $(find "$hold" -type f -name "$id-*.png" -o -type f -name 'secret*' | wc -l)"

echo "== redacted row archived before its bus picture"
id=104          # the next id the server hands out (101..103 went before)
printf '{"key":"early","oid":%d,"timestamp":%s,"summary":"Verification notification","body":"[redacted]","image":""}\n' "$id" "$(now_ms)" >> "$store/archive.jsonl"
gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications \
  --method org.freedesktop.Notifications.Notify test 0 "" Early body '[]' "$pic" 0 > /dev/null
sleep 1.5
echo "early_rows=$(jq -c '{key,oid,timestamp}' "$store/archive.jsonl" | tr '\n' ' ') hold=$(ls "$hold/bus" | tr '\n' ' ') n=$n"
echo "early=$(find "$store" -type f -name 'early*' -o -type f -name "$id-*" | wc -l) $(find "$hold" -type f -name "$id-*" -o -type f -name 'early*' | wc -l)"

echo "== capture before ingest"
magick -size 4x4 xc:red "$store/captures/cap1.png"
B capture cap1 > /dev/null 2>&1
echo "cap_before=$(find "$store" -type f -name 'cap1*' | wc -l) $(find "$hold/keys" -type f -name 'cap1.png' | wc -l)"
jq -s '.' <<< "$(row later later Later b)
$(row secret secret 'Verification notification' '[redacted]')
$(row cap1 0 Cap b)" > "$srcd/history.json"
B sync omapager > /dev/null 2>&1
echo "cap_after=$(jq -r 'select(.key == "cap1") | .image' "$store/archive.jsonl") $(find "$hold/keys" -type f -name 'cap1.png' | wc -l)"
magick -size 4x4 xc:red "$store/captures/cap2.png"
B capture cap2 > /dev/null 2>&1
jq -s '.' <<< "$(row later later Later b)
$(row secret secret 'Verification notification' '[redacted]')
$(row cap1 0 Cap b)
$(row cap2 0 'Verification notification' '[redacted]')" > "$srcd/history.json"
B sync omapager > /dev/null 2>&1
echo "cap_secret=$(jq -r 'select(.key == "cap2") | "row " + .image' "$store/archive.jsonl") $(find "$store" -type f -name 'cap2*' | wc -l) $(find "$hold" -type f -name 'cap2*' | wc -l)"

echo "== helper killed with SIGKILL"
find "$store" -type f | sort > "$tmp/store.before"
kill -KILL "$buspid" 2>/dev/null; sleep 0.3
id=$(notify Killed); sleep 0.5
echo "killed_store=$(comm -13 "$tmp/store.before" <(find "$store" -type f | sort) | wc -l)"
INNER
dbus-run-session --config-file="$tmp/bus.conf" -- bash "$tmp/inner.sh" "$tmp" "$src" "$hold" > "$tmp/out" 2>"$tmp/err"
get() { sed -n "s/^$1=//p" "$tmp/out" | tail -n 1; }

expect "older version's captures/bus and scratch are removed when the helper starts" "$(get old_left)" 0
expect "bus picture with no matching row: nothing in the store" "$(get never_store)" 0
expect "...it waits in the hold folder on tmpfs" "$(get never_hold)" 1
expect "...and a sync without its row still writes nothing to the store" "$(get never_after_sync)" 0
expect "bus picture before its row: nothing in the store, held" "$(get later_before)" "0 1"
img=$(get later_image); img=${img#file://}
if [[ -n $img && -f $img && $img == "$store/images/"* ]]; then ok "row archived later gets its picture in images/"; else no "row archived later gets its picture in images/" "image: '$img'"; fi
expect "...and the held copy is gone" "$(get later_hold)" 0
expect "redacted row archived later: no picture on the row" "$(get secret_image)" "row "
expect "...and none in the store or the hold folder" "$(get secret_files)" "0 0"
expect "redacted row archived before its picture: nothing kept anywhere" "$(get early)" "0 0"
expect "capture before ingest: moved out of the store into the hold folder" "$(get cap_before)" "0 1"
img=$(get cap_after)
if [[ $img == "file://$store/images/cap1-image.png 0" && -f $store/images/cap1-image.png ]]; then ok "...its row archived later gets it"; else no "...its row archived later gets it" "got: $img"; fi
expect "capture before ingest, redacted row later: nothing kept" "$(get cap_secret)" "row  0 0"
expect "helper killed with SIGKILL: no picture written to the store" "$(get killed_store)" 0

# No tmpfs: nothing is held, and nothing is written to the store instead.
mkdir -p "$tmp/notmpfs"
printf 'x' > "$store/captures/nt1.png"
YANC_HOLD_ROOT=$tmp/notmpfs B sync omapager > /dev/null 2>&1
expect "no tmpfs: a staged picture is not kept in the store" "$(find "$store/captures" -type f | wc -l)" 0
expect "no tmpfs: the bus helper refuses to start" "$(YANC_HOLD_ROOT=$tmp/notmpfs timeout 5 bash "$src/scripts/backend.sh" bus 2>&1 | grep -c 'no tmpfs' || true)" 2

echo
printf 'RESULT  %d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
