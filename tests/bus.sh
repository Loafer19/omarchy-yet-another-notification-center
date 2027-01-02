#!/usr/bin/env bash
# The picture path of `backend.sh bus`, piece by piece, without a notification
# server: bus.jq and bus-spool.awk fed busctl-style JSON messages (framing,
# attribution, size limits), bus_png / image_bounds_ok on crafted numbers and
# files, and bus_loop (pending list, scratch cleanup) fed events from a file.
# Temp dirs only. Parts that need magick or python3 skip themselves.
#   tests/bus.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
plugin=$(cd "$here/.." && pwd)
command -v jq >/dev/null 2>&1 || { echo "SKIP  bus (no jq)"; exit 0; }
tmp=$(mktemp -d /tmp/yanc-bus.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0
ok() { printf 'PASS  %s\n' "$1"; pass=$((pass + 1)); }
no() { printf 'FAIL  %s\n      %s\n' "$1" "${2:-}"; fail=$((fail + 1)); }
expect() { if [[ $2 == "$3" ]]; then ok "$1"; else no "$1" "got: $2 | want: $3"; fi; }

OWNER=:1.5
MAX=4194304
raw_parse() { jq -nr --arg owner "$OWNER" --argjson max "$MAX" -f "$plugin/scripts/lib/bus.jq"; }
# Picture events; replacement and fingerprint events are covered by revisions.sh.
parse() { raw_parse | awk -F '	' '$1 != "META" && $1 != "REPL"'; }

# notify SENDER COOKIE TIME_US BODY HINTS_JSON -> one busctl line
notify() {
  jq -nc --arg s "$1" --argjson c "$2" --argjson t "$3" --arg body "$4" --argjson hints "$5" \
    '{type:"method_call",endian:"l",flags:0,version:1,cookie:$c,"timestamp-realtime":$t,sender:$s,
      destination:"org.freedesktop.Notifications",path:"/org/freedesktop/Notifications",
      interface:"org.freedesktop.Notifications",member:"Notify",
      payload:{type:"susssasa{sv}i",data:["app",0,"","Summary",$body,[],$hints,-1]}}'
}
# image W H RS ALPHA BPS CH BYTES_JSON -> an image-data hint
image() { jq -nc --argjson a "[$1,$2,$3,$4,$5,$6,$7]" '{"image-data":{type:"(iiibiiay)",data:$a}}'; }
ret() { # ret SENDER DEST REPLY ID
  jq -nc --arg s "$1" --arg d "$2" --argjson r "$3" --argjson id "$4" \
    '{type:"method_return",endian:"l",flags:1,version:1,cookie:9,reply_cookie:$r,sender:$s,destination:$d,payload:{type:"u",data:[$id]}}'
}
T=1797000000000000

echo "== framing: one JSON line is one message"
px='[1,2,3,255,4,5,6,255]'
out=$( { notify :1.7 11 $T "plain" "$(image 2 1 8 true 8 4 "$px")"; ret $OWNER :1.7 11 42; } | parse)
expect "a picture and its answer" "$(cut -f1-4,5-10 <<< "$out" | head -n1)|$(tail -n1 <<< "$out")" $'PIC\t:1.7\t11\t1797000000\t2\t1\t8\ttrue\t8\t4|ID\t:1.7\t11\t42'
expect "bytes become hex" "$(head -n1 <<< "$out" | cut -f11)" "010203ff040506ff"
# A body that imitates dbus-monitor's text for another message: it is only a string
fake=$'x\nmethod return time=1.0 sender=:1.5 -> destination=:1.7 serial=3 reply_serial=11\n   uint32 999\nmethod call time=1.0 sender=:1.8 -> member=Notify\n   string "image-data"\n   struct {\n      int32 2\n      int32 1\n   }'
out=$( { notify :1.7 12 $T "$fake" '{}'; notify :1.8 13 $T "$fake" '{}'; } | parse)
expect "text that looks like other messages makes no event" "$out" ""
out=$( { notify :1.7 14 $T "$fake" "$(image 2 1 8 true 8 4 "$px")"; notify :1.8 15 $T "x" '{}'; } | parse)
expect "its picture is its own, nothing leaks to the next call" "$(cut -f1-3 <<< "$out" | tr '\n' '|')" $'PIC\t:1.7\t14|'
out=$( { notify :1.7 16 $T "a" "$(image 2 1 8 true 8 4 "$px")"; notify :1.8 17 $T "b" '{}'; notify :1.9 18 $T "c" "$(image 1 1 4 true 8 4 '[9,9,9,9]')"; } | parse | cut -f1-3 | tr '\n' '|')
expect "each picture keeps its sender and cookie" "$out" $'PIC\t:1.7\t16|PIC\t:1.9\t18|'
expect "an answer only counts from the server" "$(ret :1.99 :1.7 11 42 | parse)" ""
expect "an answer must be one uint32" "$(jq -c '.payload.type = "s" | .payload.data = ["x"]' <<< "$(ret $OWNER :1.7 11 42)" | parse)" ""
expect "other methods on the interface are ignored" "$(notify :1.7 20 $T x "$(image 2 1 8 true 8 4 "$px")" | jq -c '.member = "CloseNotification"' | parse)" ""
expect "a Notify with another signature is ignored" "$(notify :1.7 21 $T x "$(image 2 1 8 true 8 4 "$px")" | jq -c '.payload.type = "ss"' | parse)" ""
expect "the owner changing is reported" "$(jq -nc '{type:"signal",sender:"org.freedesktop.DBus",member:"NameOwnerChanged",payload:{type:"sss",data:["org.freedesktop.Notifications",":1.5",":1.6"]}}' | parse)" "OWNER"
expect "another name changing is not" "$(jq -nc '{type:"signal",sender:"org.freedesktop.DBus",member:"NameOwnerChanged",payload:{type:"sss",data:["org.example",":1.5",":1.6"]}}' | parse)" ""
expect "a client cannot fake the owner change" "$(jq -nc '{type:"signal",sender:":1.66",member:"NameOwnerChanged",payload:{type:"sss",data:["org.freedesktop.Notifications",":1.5",":1.6"]}}' | parse)" ""

echo "== limits on the picture numbers and bytes"
pic() { notify :1.7 30 $T x "$(image "$@")" | parse | cut -f1; }
b8='[1,2,3,255,4,5,6,255]'
expect "valid RGBA is taken" "$(pic 2 1 8 true 8 4 "$b8")" "PIC"
expect "valid RGB with a padded stride is taken" "$(pic 1 2 6 false 8 3 '[1,2,3,0,0,0,4,5,6]')" "PIC"
expect "the last row may stop at its pixels" "$(pic 2 2 8 true 8 4 '[1,2,3,255,4,5,6,255,1,2,3,255,4,5,6,255]')" "PIC"
expect "bits per sample other than 8" "$(pic 2 1 8 true 16 4 "$b8")" ""
expect "3 channels with alpha" "$(pic 2 1 8 true 8 3 "$b8")" ""
expect "5 channels" "$(pic 2 1 10 true 8 5 "$b8")" ""
expect "zero or negative size" "$(pic 0 1 8 true 8 4 "$b8")$(pic -2 1 8 true 8 4 "$b8")" ""
expect "a side over 4096 (few bytes)" "$(pic 5000 5000 20000 true 8 4 "$b8")" ""
expect "a rowstride shorter than the row" "$(pic 2 1 4 true 8 4 "$b8")" ""
expect "a rowstride far wider than the row" "$(pic 2 1 100000 true 8 4 "$b8")" ""
expect "a rowstride that is no multiple of the channels" "$(pic 2 1 9 true 8 4 "$b8")" ""
expect "fewer bytes than the rows need" "$(pic 2 2 8 true 8 4 "$b8")" ""
expect "more bytes than the rows hold" "$(pic 2 1 8 true 8 4 '[1,2,3,255,4,5,6,255,0]')" ""
expect "a byte over 255 or below 0" "$(pic 1 1 4 true 8 4 '[1,2,3,256]')$(pic 1 1 4 true 8 4 '[1,2,3,-1]')" ""
expect "a byte that is not a whole number" "$(pic 1 1 4 true 8 4 '[1,2,3,1.5]')$(pic 1 1 4 true 8 4 '[1,2,3,"x"]')" ""
expect "a width that is not a whole number" "$(pic 1.5 1 4 true 8 4 '[1,2,3,255]')" ""
expect "the alpha flag must be a boolean" "$(pic 1 1 4 1 8 4 '[1,2,3,255]')" ""
expect "a wrong variant signature" "$(notify :1.7 31 $T x "$(image 1 1 4 true 8 4 '[1,2,3,255]' | jq -c '.["image-data"].type = "(iiibiia)"')" | parse)" ""
# rows * rowstride over the byte cap: 1025 x 1024 RGBA is 4 MiB + 4096
bigpic() { # W H RS BYTES: a Notify with that many zero bytes
  jq -nc --argjson w "$1" --argjson h "$2" --argjson rs "$3" --argjson n "$4" \
    '{type:"method_call",cookie:30,"timestamp-realtime":1797000000000000,sender:":1.7",interface:"org.freedesktop.Notifications",member:"Notify",
      payload:{type:"susssasa{sv}i",data:["a",0,"","s","b",[],{"image-data":{type:"(iiibiiay)",data:[$w,$h,$rs,true,8,4,[range(0;$n)|0]]}},-1]}}'
}
expect "over the byte cap" "$(bigpic 1025 1024 4100 4198400 | parse | head -c 20)" ""
expect "just under the byte cap" "$(bigpic 1024 1024 4096 4194304 | parse | cut -f1 | head -c 20)" "PIC"
expect "a bad picture falls back to its image-path" \
  "$(notify :1.7 32 $T x "$(jq -nc --argjson i "$(image 5000 5000 20000 true 8 4 "$b8")" '$i + {"image-path":{type:"s",data:"file:///tmp/a.png"}}')" | parse | cut -f1,5)" $'PATH\t/tmp/a.png'
expect "image-path: no .. in it" "$(notify :1.7 33 $T x '{"image-path":{"type":"s","data":"/tmp/../etc/x.png"}}' | parse)" ""
expect "image-path: not a relative one" "$(notify :1.7 34 $T x '{"image-path":{"type":"s","data":"a.png"}}' | parse)" ""
expect "image-path: not another type" "$(notify :1.7 35 $T x '{"image-path":{"type":"i","data":5}}' | parse)" ""
expect "the hints are the only place pictures come from" "$(notify :1.7 36 $T x '{}' | jq -c '.payload.data[4] = "image-data"' | parse)" ""

echo "== scratch: spool"
mkdir -p "$tmp/spool"
line=$(printf 'PIC\t:1.7\t11\t1797000000\t2\t1\t8\ttrue\t8\t4\t010203ff040506ff')
printf '%s\nID\t:1.7\t11\t42\nOWNER\n' "$line" | SPOOL_DIR=$tmp/spool awk -f "$plugin/scripts/lib/bus-spool.awk" > "$tmp/spool.out"
expect "the spool keeps hex in a file, the line is short" "$(head -n1 "$tmp/spool.out" | cut -f1-10 | tr '\t' ' ') $(wc -c < "$tmp/spool/1.hex")" "PIC :1.7 11 1797000000 2 1 8 true 8 4 16"
expect "...and names it as the last field" "$(head -n1 "$tmp/spool.out" | cut -f11)" "$tmp/spool/1.hex"
expect "other events pass through" "$(tail -n2 "$tmp/spool.out" | tr '\n' ' ')" $'ID\t:1.7\t11\t42 OWNER '
rm -f "$tmp/spool"/*
for i in 1 2 3 4 5 6 7 8; do : > "$tmp/spool/old$i.hex"; done
printf '%s\n' "$line" | SPOOL_DIR=$tmp/spool awk -f "$plugin/scripts/lib/bus-spool.awk" > "$tmp/spool.out"
expect "a full spool drops the picture, no new file" "$(wc -c < "$tmp/spool.out") $(find "$tmp/spool" -type f | wc -l)" "0 8"
printf 'PIC\ta\tb\n' | SPOOL_DIR=$tmp/spool awk -f "$plugin/scripts/lib/bus-spool.awk" > "$tmp/spool.out"
expect "a short PIC line is dropped" "$(wc -c < "$tmp/spool.out")" "0"

echo "== bus_png and image_bounds_ok"
captures=$tmp/cap; store=$tmp/store; archive=$tmp/archive; trash=$tmp/trash; previews=1; settings_file=$tmp/none
lib=$plugin/scripts/lib
mkdir -p "$captures"
# shellcheck source=../scripts/lib/images.sh
. "$lib/images.sh"
# shellcheck source=../scripts/lib/bus.sh
. "$lib/picture-match.sh"
# shellcheck source=../scripts/lib/bus.sh
. "$lib/bus.sh"
hold_meta=$tmp/meta; mkdir -p "$hold_meta"
hexf() { printf '%s' "$2" > "$tmp/$1.hex"; echo "$tmp/$1.hex"; }
rgba8=010203ff040506ff
expect "bus_png: more rows than the file has" "$(bus_png "$(hexf a "$rgba8")" 2 2 8 true 8 4 "$tmp/o.png"; echo $?)" "1"
expect "bus_png: a side over 4096" "$(bus_png "$(hexf a "$rgba8")" 5000 1 20000 true 8 4 "$tmp/o.png"; echo $?)" "1"
expect "bus_png: a rowstride far over the row" "$(bus_png "$(hexf a "$rgba8")" 2 1 4000 true 8 4 "$tmp/o.png"; echo $?)" "1"
expect "bus_png: over the byte cap" "$(bus_png "$(hexf a "$rgba8")" 1025 1024 4100 true 8 4 "$tmp/o.png"; echo $?)" "1"
expect "bus_png: 16 bits" "$(bus_png "$(hexf a "$rgba8")" 2 1 8 true 16 4 "$tmp/o.png"; echo $?)" "1"
expect "bus_png: a size with a leading zero" "$(bus_png "$(hexf a "$rgba8")" 02 1 8 true 8 4 "$tmp/o.png"; echo $?)" "1"
expect "bus_png: a hex file longer than the rows" "$(bus_png "$(hexf a "${rgba8}00")" 2 1 8 true 8 4 "$tmp/o.png"; echo $?)" "1"
expect "bus_png: a hex file of odd length" "$(bus_png "$(hexf a "${rgba8}0")" 2 1 8 true 8 4 "$tmp/o.png"; echo $?)" "1"
ln -sf "$tmp/a.hex" "$tmp/link.hex"
expect "bus_png: a symlink is no hex file" "$(bus_png "$tmp/link.hex" 2 1 8 true 8 4 "$tmp/o.png"; echo $?)" "1"
expect "bus_png: nothing was written by any of them" "$(find "$tmp" -maxdepth 1 \( -name 'o.png' -o -name '*.raw' \) | wc -l)" "0"
if command -v magick >/dev/null 2>&1; then
  bus_png "$(hexf a "$rgba8")" 2 1 8 true 8 4 "$tmp/o.png"
  expect "bus_png: a valid picture converts (2x1, red then blue)" "$(magick "$tmp/o.png" -alpha set -format '%wx%h %[pixel:p{0,0}] %[pixel:p{1,0}]' info: 2>/dev/null)" "2x1 srgba(1,2,3,1) srgba(4,5,6,1)"
else echo "SKIP  bus_png conversion (no magick)"; fi

if command -v python3 >/dev/null 2>&1; then
  python3 - "$tmp" <<'PY'
import struct, sys, zlib
d = sys.argv[1]
def png(path, w, h, depth=1, ctype=0, rowbytes=None):
    def chunk(t, b): return struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b))
    z = zlib.compressobj(9)
    rb = rowbytes if rowbytes is not None else (w * depth + 7) // 8
    row = b"\0" + b"\0" * rb
    data = b""
    for _ in range(h): data += z.compress(row)
    data += z.flush()
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, depth, ctype, 0, 0, 0)) + chunk(b"IDAT", data) + chunk(b"IEND", b""))
png(d + "/small.png", 64, 48)
png(d + "/wide.png", 20000, 100)
png(d + "/bomb.png", 30000, 30000)
PY
  ls -la "$tmp/bomb.png" | awk '{ print "      (bomb.png: " $5 " bytes)" }'
  file_ok() { if image_bounds_ok "$1"; then echo ok; else echo no; fi; }
  expect "image_bounds_ok: a small picture" "$(file_ok "$tmp/small.png")" "ok"
  expect "image_bounds_ok: a side over the limit" "$(file_ok "$tmp/wide.png")" "no"
  expect "image_bounds_ok: a small file that decodes to 900 MP" "$(file_ok "$tmp/bomb.png")" "no"
  expect "image_bounds_ok: not a picture" "$(file_ok "$here/run.sh")" "no"
  # the IHDR fallback, without magick
  expect "image_bounds_ok without magick: small ok, bomb refused" "$( (magick() { return 127; }; command() { if [[ $2 == magick ]]; then return 1; fi; builtin command "$@"; }; echo "$(file_ok "$tmp/small.png") $(file_ok "$tmp/bomb.png")") )" "ok no"
  printf 'GIF89a\x40\x00\x30\x00\x00\x00\x00' > "$tmp/small.gif"; printf 'GIF89a\xff\xff\xff\xff\x00\x00\x00' > "$tmp/big.gif"
  expect "image_bounds_ok without magick: GIF sizes from the header" "$( (command() { if [[ $2 == magick ]]; then return 1; fi; builtin command "$@"; }; echo "$(file_ok "$tmp/small.gif") $(file_ok "$tmp/big.gif")") )" "ok no"
  # store_image refuses the bomb and keeps the small one
  images=$tmp/images; mkdir -p "$images"
  command -v file >/dev/null 2>&1 && {
    expect "store_image: keeps a small picture" "$(store_image "$tmp/small.png" k1 image | sed 's#.*/##')" "k1-image.png"
    expect "store_image: refuses the bomb, leaves nothing" "$(store_image "$tmp/bomb.png" k2 image; echo "$(ls "$images" | grep -c k2)")" "0"
    ln -s "$tmp/bomb.png" "$tmp/bomb2.png"
  }
else echo "SKIP  image_bounds_ok (no python3)"; fi

echo "== bus_loop: pending list and scratch"
scratch=$tmp/scratch; mkdir -p "$scratch"
bus_dir=$captures/bus; mkdir -p "$bus_dir"
monitor=$$
previews_enabled() { return 0; }
with_lock() { "$@"; }
attached=()
bus_attach() { attached+=("$1:$2:${3##*/}"); }
bus_png() { [[ $2 == 99 ]] && return 1; printf 'png' > "${8}"; }   # width 99 = unconvertible
bus_copy() { printf 'png' > "$2"; }
now=$(date +%s)
run_loop() {
  while IFS= read -r event; do
    case $event in
      PIC$'\t'*|PATH$'\t'*)
        IFS=$'\t' read -r ev_kind ev_sender ev_cookie _ <<< "$event"
        printf 'META\t%s\t%s\t%s\n' "$ev_sender" "$ev_cookie" '["app","Summary","plain"]' ;;
    esac
    printf '%s\n' "$event"
  done < "$tmp/events" > "$tmp/events.meta"
  exec 4< "$tmp/events.meta"; bus_loop "$$" "" "$scratch" 2>/dev/null; local rc=$?; exec 4<&-; return $rc;
}
ev() { printf '%s\n' "$@"; }
mk() { : > "$scratch/$1.hex"; echo "$scratch/$1.hex"; }
# 20 pictures nobody answers: the list stays at its cap, the files of the dropped ones go
{ for n in $(seq 1 20); do printf 'PIC\t:1.7\t%d\t%d\t2\t1\t8\ttrue\t8\t4\t%s\n' "$n" "$now" "$(mk h$n)"; done; } > "$tmp/events"
run_loop
expect "unanswered pictures: at most 16 kept" "$(find "$scratch" -type f | wc -l)" "16"
expect "...the oldest were dropped" "$(find "$scratch" -type f -name '*.png' | sed 's#.*-##' | sort -n | head -n1)" "5.png"
expect "...and no hex file is left" "$(find "$scratch" -name '*.hex*' | wc -l)" "0"
# an answer claims one (the same run: the pending list lives in the loop)
rm -f "$scratch"/* "$bus_dir"/*
{ for n in 1 2 3; do printf 'PIC\t:1.7\t%d\t%d\t2\t1\t8\ttrue\t8\t4\t%s\n' "$n" "$now" "$(mk g$n)"; done
  printf 'ID\t:1.7\t2\t42\n'; printf 'ID\t:1.9\t3\t43\n'; } > "$tmp/events"; attached=()
run_loop
expect "an answer moves its picture to bus/ and attaches it" "${attached[*]} $(find "$bus_dir" -type f | wc -l) $(find "$scratch" -type f | sort | sed 's#.*/##' | tr '\n' ' ')" "42:$now:42-$now.png 1 1.7-1.png 1.7-3.png "
# discards
rm -f "$scratch"/*
{ printf 'PIC\tbad sender\t1\t%d\t2\t1\t8\ttrue\t8\t4\t%s\n' "$now" "$(mk bad1)"
  printf 'PIC\t:1.7\t2\t%d\t99\t1\t8\ttrue\t8\t4\t%s\n' "$now" "$(mk bad2)"
  printf 'PIC\t:1.7\t3\t%d\t2\t1\t8\ttrue\t8\t4\t%s\n' "$now" "/etc/passwd"
  printf 'PATH\t:1.7\t4\t%d\t/nonexistent\n' "$now"; } > "$tmp/events"
run_loop
expect "refused, unconvertible and misplaced pictures leave nothing in scratch" "$(find "$scratch" -type f | wc -l)" "1"
expect "...but the plain path one waits for its answer" "$(find "$scratch" -type f | sed 's#.*/##')" "1.7-4.png"
# the same call twice: one file
rm -f "$scratch"/*
{ printf 'PIC\t:1.7\t5\t%d\t2\t1\t8\ttrue\t8\t4\t%s\n' "$now" "$(mk r1)"; printf 'PIC\t:1.7\t5\t%d\t2\t1\t8\ttrue\t8\t4\t%s\n' "$now" "$(mk r2)"; } > "$tmp/events"
run_loop
expect "a repeated call keeps one picture" "$(find "$scratch" -type f | wc -l)" "1"
# too old to wait for
rm -f "$scratch"/*
{ printf 'PATH\t:1.7\t6\t%d\t/x\n' "$((now - 300))"; printf 'OWNER\n'; } > "$tmp/events"
run_loop
expect "a picture older than the wait is dropped" "$(find "$scratch" -type f | wc -l)" "0"
# bus/ is capped
rm -f "$bus_dir"/* "$scratch"/*
for n in $(seq 1 70); do : > "$bus_dir/$n-100.png"; touch -d "@$((1700000000 + n))" "$bus_dir/$n-100.png"; done
{ printf 'PATH\t:1.7\t8\t%d\t/x\n' "$now"; printf 'ID\t:1.7\t8\t500\n'; } > "$tmp/events"
run_loop
expect "bus/ keeps the newest 64" "$(find "$bus_dir" -type f | wc -l) $(find "$bus_dir" -name '500-*' | wc -l) $(find "$bus_dir" -name '1-100.png' | wc -l)" "64 1 0"

echo
printf 'RESULT  %d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
