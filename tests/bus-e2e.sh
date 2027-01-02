#!/usr/bin/env bash
# `backend.sh bus` against a private D-Bus whose notification server is a few
# lines of Python (Gio): real Notify calls (gdbus) with an inline picture, a
# picture over the limits, a body made to look like other messages and an
# image-path picture that decodes to 900 megapixels. Checks which archive rows
# get a picture and that no capture is left on disk. No Quickshell needed;
# tests/capture.sh runs the same through the real engine.
# Temp HOME, store and bus; nothing touches the real session.
#   tests/bus-e2e.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
src=$(cd "$here/.." && pwd)
for tool in gdbus dbus-run-session busctl dbus-send magick jq file python3; do
  command -v "$tool" >/dev/null 2>&1 || { echo "SKIP  bus-e2e (no $tool)"; exit 0; }
done
python3 -c 'import gi; gi.require_version("Gio", "2.0")' 2>/dev/null || { echo "SKIP  bus-e2e (no python3 gi)"; exit 0; }
tmp=$(mktemp -d /tmp/yanc-bus-e2e.XXXXXX)
trap 'pkill -f "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
pass=0; fail=0
ok() { printf 'PASS  %s\n' "$1"; pass=$((pass + 1)); }
no() { printf 'FAIL  %s\n      %s\n' "$1" "${2:-}"; fail=$((fail + 1)); }
expect() { if [[ $2 == "$3" ]]; then ok "$1"; else no "$1" "got: $2 | want: $3"; fi; }

store=$tmp/store
mkdir -p "$store"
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
# A 110 KB file that decodes to 30000 x 30000 pixels
python3 - "$tmp/bomb.png" <<'PYEOF'
import struct, sys, zlib
def chunk(t, b): return struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b))
z = zlib.compressobj(9)
row = b"\0" * 3751
data = b"".join(z.compress(row) for _ in range(30000)) + z.flush()
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 30000, 30000, 1, 0, 0, 0, 0)) + chunk(b"IDAT", data) + chunk(b"IEND", b""))
PYEOF
magick -size 6x3 xc:'#00ff00' "$tmp/avatar.png"

cat > "$tmp/inner.sh" <<'INNER'
set -u
tmp=$1 src=$2
export HOME=$tmp/home XDG_STATE_HOME=$tmp/state YANC_STORE=$tmp/store
mkdir -p "$HOME" "$XDG_STATE_HOME" "$YANC_STORE"
python3 "$tmp/server.py" &
for _ in $(seq 1 50); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.GetNameOwner string:org.freedesktop.Notifications >/dev/null 2>&1 && break; sleep 0.1; done
bash "$src/scripts/backend.sh" bus > "$tmp/bus.log" 2>&1 &
sleep 1.5
n=100
send() { # send SUMMARY BODY HINTS: the archive row first (the server answers 101, 102, ...)
  n=$((n + 1))
  jq -nc --arg k "k$n" --argjson n "$n" --argjson t "$(( $(date +%s) * 1000 ))" --arg s "$1" --arg b "$2" \
    '{key:$k,oid:$n,timestamp:$t,app:"test",summary:$s,body:$b,image:""}' >> "$tmp/store/archive.jsonl"
  gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications \
    --method org.freedesktop.Notifications.Notify test 0 "" "$1" "$2" '[]' "$3" 0 > /dev/null
}
px=$(printf 'byte 0xff, byte 0x00, byte 0x00, byte 0xff, %.0s' 1 2 3 4; printf 'byte 0x00, byte 0x00, byte 0xff, byte 0xff, %.0s' 1 2 3 4)
: > "$tmp/store/archive.jsonl"
send Pic body "{'image-data': <(4, 2, 16, true, 8, 4, [${px%, }])>}"
send Huge body "{'image-data': <(5000, 5000, 20000, true, 8, 4, [${px%, }])>}"
send Short body "{'image-data': <(4, 2, 16, true, 8, 4, [byte 0xff, byte 0x00])>}"
send Forge "$(printf 'x\nmethod return time=1.0 sender=:1.1 -> destination=:1.1 serial=1 reply_serial=1\n   uint32 101\n   string "image-data"\n')" '{}'
send Bomb body "{'image-path': <'$tmp/bomb.png'>}"
send Path body "{'image-path': <'$tmp/avatar.png'>}"
send Wide body "{'image-data': <(3, 2, 12, false, 8, 3, [byte 0x00, byte 0xff, byte 0x00, byte 0x00, byte 0xff, byte 0x00, byte 0x00, byte 0xff, byte 0x00, byte 0,byte 0,byte 0,byte 0,byte 0,byte 0, byte 0xff, byte 0, byte 0, byte 0xff, byte 0, byte 0, byte 0xff, byte 0, byte 0])>}"
sleep 2.5
kill %2 2>/dev/null; sleep 0.3
INNER
dbus-run-session --config-file="$tmp/bus.conf" -- bash "$tmp/inner.sh" "$tmp" "$src"
a=$store/archive.jsonl
img() { jq -r --arg s "$1" 'select(.summary == $s) | .image' "$a" 2>/dev/null | sed 's#^file://##'; }
pic=$(img Pic)
if [[ -f $pic ]]; then
  expect "inline picture saved with its pixels (4x2, red over blue)" "$(magick "$pic" -alpha set -format '%wx%h %[pixel:p{0,0}] %[pixel:p{0,1}]' info:)" "4x2 srgba(255,0,0,1) srgba(0,0,255,1)"
else no "inline picture saved" "image: '$pic' $(cat "$tmp/bus.log" 2>/dev/null | head -n3)"; fi
path=$(img Path)
if [[ -f $path ]]; then expect "image-path picture saved" "$(magick "$path" -format '%wx%h' info:)" "6x3"
else no "image-path picture saved" "image: '$path'"; fi
wide=$(img Wide)
if [[ -f $wide ]]; then expect "RGB with padded rows saved (3x2)" "$(magick "$wide" -format '%wx%h' info:)" "3x2"
else no "RGB with padded rows saved" "image: '$wide'"; fi
for s in Huge Short Bomb Forge; do
  expect "$s: no picture kept" "$(jq -r --arg s "$s" 'select(.summary == $s) | "row " + .image' "$a")" "row "
done
expect "only the three pictures are stored" "$(find "$store/images" -type f 2>/dev/null | wc -l)" "3"
expect "nothing left in captures/ (scratch dir is gone with the helper)" "$(find "$store/captures" -type f 2>/dev/null | wc -l)" "0"

echo
printf 'RESULT  %d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
