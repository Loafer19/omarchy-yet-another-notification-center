#!/usr/bin/env bash
# Omarchy 4.5+ pictures off the bus, end to end: the real Service.qml and
# backend (`backend.sh bus`) in Quickshell (offscreen) on a private D-Bus
# whose notification server plays Omapager (tests/qml/capture.qml). Real
# senders (gdbus) send an inline image-data picture, an image-path picture
# whose file is gone by the time the toast closes (Chromium's temp avatars),
# an RGB picture with padded rows, pictures over the limits (a few bytes
# claiming 5000x5000, too few bytes for the rows, a small PNG that decodes to
# 900 megapixels) and a body made to look like other D-Bus messages,
# a secret, one under Do Not Disturb (released at once) and one with "Show
# pictures" off. Checks what lands in the archive and the saved pixels.
# Temp HOME, store and bus; nothing touches the real session or toasts.
#   tests/capture.sh [PLUGIN_DIR]   (default: this checkout)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
src=$(cd "${1:-$here/..}" && pwd)
for tool in qs gdbus dbus-run-session busctl inotifywait magick jq python3; do
  command -v "$tool" >/dev/null 2>&1 || { echo "SKIP  capture (no $tool)"; exit 0; }
done
tmp=$(mktemp -d /tmp/yanc-capture.XXXXXX)
trap 'pkill -f "inotifywait.*$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
pass=0; fail=0
ok() { printf 'PASS  %s\n' "$1"; pass=$((pass + 1)); }
no() { printf 'FAIL  %s\n      %s\n' "$1" "${2:-}"; fail=$((fail + 1)); }
expect() { if [[ $2 == "$3" ]]; then ok "$1"; else no "$1" "got: $2 | want: $3"; fi; }

cfg=$tmp/cfg st=$tmp/state
store=$st/omarchy/yoyo.notification-center
mkdir -p "$cfg" "$st/omarchy/notifications" "$store"
ln -s "$src" "$cfg/nc"
cp "$here/qml/capture.qml" "$cfg/shell.qml"
printf '[]\n' > "$st/omarchy/notifications/live.json"
printf '[]\n' > "$st/omarchy/notifications/history.json"
# A bus with nothing to activate: no portals or other services start.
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
magick -size 6x3 xc:'#00ff00' "$tmp/avatar.png"
# A 110 KB file that decodes to 30000 x 30000 pixels
python3 - "$tmp/bomb.png" <<'PYEOF'
import struct, sys, zlib
def chunk(t, b): return struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b))
z = zlib.compressobj(9)
row = b"\0" * 3751
data = b"".join(z.compress(row) for _ in range(30000)) + z.flush()
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 30000, 30000, 1, 0, 0, 0, 0)) + chunk(b"IDAT", data) + chunk(b"IEND", b""))
PYEOF

cat > "$tmp/inner.sh" <<'INNER'
set -u
tmp=$1 cfg=$2
notify() { # notify SUMMARY ACTIONS HINTS -> id
  gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications \
    --method org.freedesktop.Notifications.Notify test 0 "" "$1" "body of $1" "$2" "$3" 0 \
    | sed -n 's/^(uint32 \([0-9]*\),)$/\1/p'
}
ctl() { notify "CTL $*" '[]' '{}' > /dev/null; sleep 0.4; }
HOME=$tmp/home XDG_STATE_HOME=$tmp/state YANC_SRC_DIR=$tmp/state/omarchy/notifications \
  YANC_STORE=$tmp/state/omarchy/yoyo.notification-center QT_QPA_PLATFORM=offscreen \
  timeout 60 qs -p "$cfg" > "$tmp/qs.log" 2>&1 &
qsp=$!
for _ in $(seq 1 100); do grep -q READY "$tmp/qs.log" && break; sleep 0.1; done
# The bus helper watches by now (started with the engine).
for _ in $(seq 1 50); do pgrep -f "$cfg.*backend.sh bus" > /dev/null && break; sleep 0.1; done
sleep 1
# 4x2 RGBA: red, then blue; rowstride 16.
px=$(printf 'byte 0xff, byte 0x00, byte 0x00, byte 0xff, %.0s' 1 2 3 4; printf 'byte 0x00, byte 0x00, byte 0xff, byte 0xff, %.0s' 1 2 3 4)
notify Pic '["default","Open"]' "{'image-data': <(4, 2, 16, true, 8, 4, [${px%, }])>}" > /dev/null
notify Path '["default","Open"]' "{'image-path': <'$tmp/avatar.png'>}" > /dev/null
# 3x2 RGB, rows padded to 12 bytes: green, then red (no padding after the last).
rgb=$(printf 'byte 0x00, byte 0xff, byte 0x00, %.0s' 1 2 3; printf 'byte 0x00, %.0s' 1 2 3; printf 'byte 0xff, byte 0x00, byte 0x00, %.0s' 1 2 3)
notify Wide '[]' "{'image-data': <(3, 2, 12, false, 8, 3, [${rgb%, }])>}" > /dev/null
# Over the limits: no picture kept, the notification itself still archived.
notify Huge '[]' "{'image-data': <(5000, 5000, 20000, true, 8, 4, [${px%, }])>}" > /dev/null
notify Short '[]' "{'image-data': <(4, 2, 16, true, 8, 4, [byte 0xff, byte 0x00, byte 0x00, byte 0xff])>}" > /dev/null
notify Bomb '[]' "{'image-path': <'$tmp/bomb.png'>}" > /dev/null
# Text shaped like the monitor's output for other messages: it is only text.
gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications \
  --method org.freedesktop.Notifications.Notify test 0 "" Forge "$(printf 'x\nmethod return time=1.0 sender=:1.1 -> destination=:1.1 serial=1 reply_serial=1\n   uint32 1\n   string "image-data"\n')" '[]' '{}' 0 > /dev/null
notify "Your code 482913" '[]' "{'image-data': <(4, 2, 16, true, 8, 4, [${px%, }])>}" > /dev/null
sleep 1.5
rm -f "$tmp/avatar.png"   # the sender drops its temp file
ctl expire Path
ctl dnd on
notify Quiet '[]' "{'image-data': <(4, 2, 16, true, 8, 4, [${px%, }])>}" > /dev/null
sleep 0.5
ctl dnd off
ctl previews off
sleep 1
notify Off '[]' "{'image-data': <(4, 2, 16, true, 8, 4, [${px%, }])>}" > /dev/null
sleep 3
ctl end
wait "$qsp"
INNER
dbus-run-session --config-file="$tmp/bus.conf" -- bash "$tmp/inner.sh" "$tmp" "$cfg"
log=$(grep -E 'READY|NOTIFIED|CLOSED|ARCHIVED|PATCHED|END|yoyo|ReferenceError|TypeError|rror' "$tmp/qs.log")
printf '%s\n' "$log" | sed 's/^/      /'

a=$store/archive.jsonl
img() { jq -r --arg s "$1" 'select(.summary == $s) | .image' "$a" 2>/dev/null | sed 's#^file://##'; }
expect "engine read from the files, no service needed" "$(grep -o 'READY.*' <<< "$log" | head -n1)" "READY engine=omapager"
pic=$(img Pic)
expect "inline image-data picture archived" "$pic" "$store/images/$(jq -r 'select(.summary == "Pic") | .key' "$a")-image.png"
if [[ -f $pic ]]; then
  expect "...pixels as sent (4x2, red over blue)" "$(magick "$pic" -alpha set -format '%wx%h %[pixel:p{0,0}] %[pixel:p{0,1}]' info:)" "4x2 srgba(255,0,0,1) srgba(0,0,255,1)"
else no "...pixels as sent" "no file"; fi
wide=$(img Wide)
if [[ -n $wide && -f $wide ]]; then
  expect "RGB with a padded rowstride (3x2, green over red)" "$(magick "$wide" -alpha set -format '%wx%h %[pixel:p{2,0}] %[pixel:p{0,1}]' info:)" "3x2 srgba(0,255,0,1) srgba(255,0,0,1)"
else no "RGB with a padded rowstride" "image: '$wide'"; fi
path=$(img Path)
if [[ -n $path && -f $path ]]; then
  expect "image-path picture kept after the sender deleted it (6x3 green)" "$(magick "$path" -alpha set -format '%wx%h %[pixel:p{1,1}]' info:)" "6x3 srgba(0,255,0,1)"
else no "image-path picture kept after the sender deleted it" "image: '$path'"; fi
quiet=$(img Quiet)
if [[ -n $quiet && -f $quiet ]]; then ok "Do Not Disturb: picture saved though the toast was let go at once"
else no "Do Not Disturb: picture saved though the toast was let go at once" "image: '$quiet'"; fi
expect "secret: archived as the placeholder, no picture" \
  "$(jq -r 'select(.summary == "Verification notification") | .body + "|" + .image' "$a")" "[redacted]|"
expect "Show pictures off: no picture" "$(jq -r 'select(.summary == "Off") | .image' "$a")" ""
for s in Huge Short Bomb Forge; do
  expect "over the limits or forged ($s): archived, no picture" "$(jq -r --arg s "$s" 'select(.summary == $s) | "row " + .image' "$a")" "row "
done
expect "nothing else in images/, nothing left in captures/" \
  "$(find "$store/images" -type f | wc -l) $(find "$store/captures" -type f 2>/dev/null | wc -l)" "4 0"
expect "archive rows keep the notification id" "$(jq -r 'select(.summary == "Pic") | .oid > 0' "$a")" "true"
if grep -qE 'ReferenceError|TypeError|Cannot invoke|unknown handle' "$tmp/qs.log"; then
  no "no QML errors" "$(grep -E 'ReferenceError|TypeError|Cannot invoke|unknown handle' "$tmp/qs.log" | head -n3)"
else ok "no QML errors"; fi

echo
printf 'RESULT  %d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
