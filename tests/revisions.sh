#!/usr/bin/env bash
# Defensive regression checks: pictures belong to one exact notification
# revision, whichever arrives first. Synthetic local fixtures only.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
plugin_root=$(cd "$here/.." && pwd)
lib=$plugin_root/scripts/lib
for tool in jq file sha256sum flock; do
  command -v "$tool" >/dev/null 2>&1 || { echo "SKIP  revisions (no $tool)"; exit 0; }
done
tmp=$(mktemp -d /tmp/yanc-revisions.XXXXXX)
hold_root=""
if [[ -d /dev/shm && $(stat -f -c %T /dev/shm) == tmpfs ]]; then
  hold_root=$(mktemp -d /dev/shm/yanc-revisions.XXXXXX)
else
  rm -rf "$tmp"; echo "SKIP  revisions (no tmpfs)"; exit 0
fi
trap 'rm -rf -- "$tmp" "$hold_root"' EXIT
export HOME=$tmp/home XDG_STATE_HOME=$tmp/state YANC_STORE=$tmp/store YANC_SRC_DIR=$tmp/src YANC_HOLD_ROOT=$hold_root
unset YANC_PREVIEWS
mkdir -p "$HOME" "$YANC_STORE" "$YANC_SRC_DIR"
umask 077
for f in common images picture-match legacy omapager bus store; do . "$lib/$f.sh"; done
ensure_store

pass=0; fail=0
expect() {
  if [[ $2 == "$3" ]]; then printf 'PASS  %s\n' "$1"; pass=$((pass+1))
  else printf 'FAIL  %s\n      got: %s | want: %s\n' "$1" "$2" "$3"; fail=$((fail+1)); fi
}
printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\0\1\0\0\0\1\x08\x06\0\0\0\x1f\x15\xc4\x89\0\0\0\rIDATx\x9cc\xf8\xff\xff?\0\x05\xfe\x02\xfe\xa7\x35\x81\x84\0\0\0\0IEND\xae\xb8\x60\x82' > "$tmp/public.gif"
{ cat "$tmp/public.gif"; printf 'private'; } > "$tmp/private.gif"
t=$(date +%s)

reset() {
  : > "$archive"; : > "$trash"; : > "$ledger"
  printf '[]\n' > "$engine_live"; printf '[]\n' > "$engine_history"
  rm -rf -- "$images" "$captures" "$hold/bus" "$hold/keys" "$hold/meta"
  mkdir -p "$images" "$captures" "$hold/bus" "$hold/keys" "$hold/meta"
}
source_row() {
  local key=$1 kind=$2 summary body app=Test
  case $kind in
    private) summary='Verification notification'; body='[redacted]'; app="" ;;
    other) summary='Other public notification'; body='Other body' ;;
    *) summary='Public notification'; body='Public body' ;;
  esac
  jq -nc --arg k "$key" --arg s "$summary" --arg b "$body" --arg a "$app" --argjson t "$t" \
    '{key:$k,originalId:42,app:$a,summary:$s,body:$b,ts:$t}'
}
live() { source_row "$1" "$2" | jq -sc . > "$engine_live"; }
picture() {
  local kind=${1:-public} offset=${2:-0} summary body src f hash
  case $kind in
    private) summary=Secret; body='Synthetic private content'; src=$tmp/private.gif ;;
    *) summary='Public notification'; body='Public body'; src=$tmp/public.gif ;;
  esac
  f="$bus_dir/42-$((t + offset)).png"
  cp "$src" "$f"
  hash=$(jq -nc --arg s "$summary" --arg b "$body" '["Test",$s,$b]' | picture_hash)
  printf '%s\n' "$hash" > "$hold_meta/${f##*/}.sha256"
  printf '%s' "$f"
}
attach() { local f; f=$(picture "${1:-public}"); bus_attach 42 "$t" "$f"; }
saved() { find "$images" -type f | wc -l; }
held() { find "$hold/bus" -type f -name '*.png' | wc -l; }
state() { printf '%s %s' "$(saved)" "$(held)"; }

reset
f=$(picture public)
expect "picture before row stays in memory" "$(state)" "0 1"
expect "held picture is on tmpfs" "$(stat -f -c %T "$f")" tmpfs
live n1 public
ingest_engine >/dev/null
expect "picture before row: matching public picture saved" "$(state)" "1 0"

reset
live n1 public; ingest_engine >/dev/null
attach public >/dev/null
expect "row before picture: matching public picture saved" "$(state)" "1 0"

reset
live n1 public
cp "$engine_live" "$engine_history"
picture public >/dev/null
ingest_engine >/dev/null
expect "identical live and history copies are one revision" "$(saved)" "1"

for key in n1 n2; do
  reset
  live n1 public; ingest_engine >/dev/null
  live "$key" private
  attach private >/dev/null
  expect "old public row, redacted replacement $key in source: nothing saved" "$(saved)" "0"
  ingest_engine >/dev/null
  attach private >/dev/null
  expect "redacted replacement $key before its picture: nothing saved" "$(state)" "0 0"

  reset
  picture private >/dev/null
  live n1 public
  ingest_engine >/dev/null
  expect "private picture before old public row: not saved" "$(saved)" "0"
  live "$key" private
  ingest_engine >/dev/null
  expect "private picture, then redacted replacement $key: dropped" "$(state)" "0 0"
done

reset
picture public >/dev/null
live n1 private
ingest_engine >/dev/null
expect "public picture and redacted row: dropped" "$(state)" "0 0"

reset
live n1 public; ingest_engine >/dev/null
live n1 private
cp "$tmp/private.gif" "$captures/n1.png"
capture_one n1 >/dev/null
expect "keyed capture checks the current source revision" "$(saved) $(find "$hold/keys" -type f | wc -l)" "0 0"

reset
live n1 public; ingest_engine >/dev/null
live n1 other
cp "$tmp/public.gif" "$captures/n1.png"
capture_one n1 >/dev/null
expect "keyed capture with conflicting revisions: dropped" "$(saved)" "0"

reset
cp "$tmp/public.gif" "$captures/n1.png"
capture_one n1 >/dev/null
live n1 public
ingest_engine >/dev/null
expect "keyed capture before its matching row: saved" "$(saved)" "1"

reset
{ source_row n1 public; source_row n2 public; } | jq -sc . > "$engine_live"
picture public >/dev/null
ingest_engine >/dev/null
expect "picture before two identical matching rows: dropped" "$(state)" "0 0"
attach public >/dev/null
expect "two identical matching rows before picture: dropped" "$(state)" "0 0"

reset
live n1 public
picture public 0 >/dev/null
picture private 1 >/dev/null
ingest_engine >/dev/null
expect "two held pictures before row: both dropped" "$(state)" "0 0"

reset
live n1 public; ingest_engine >/dev/null
f=$(picture public 0)
picture private 1 >/dev/null
bus_attach 42 "$t" "$f" >/dev/null
expect "two pictures after row: both dropped" "$(state)" "0 0"

reset
live n1 public
jq -nc --argjson t "$t" '{key:"n1",oid:42,app:"Test",summary:"Verification notification",body:"[redacted]",timestamp:($t*1000),image:""}' > "$trash"
picture public >/dev/null
ingest_engine >/dev/null
expect "conflicting redacted copy in Trash: nothing saved" "$(state)" "0 0"

reset
live n1 public; ingest_engine >/dev/null
f=$(picture public)
rm -f "$hold_meta/${f##*/}.sha256"
bus_attach 42 "$t" "$f" >/dev/null
expect "picture without a content fingerprint: dropped" "$(state)" "0 0"

reset
live n1 public; ingest_engine >/dev/null
printf '[broken' > "$engine_live"
attach public >/dev/null
expect "unreadable source revision: nothing saved" "$(saved)" "0"

reset
live n1 public; ingest_engine >/dev/null
cp "$tmp/public.gif" "$captures/n1.png"
cp "$tmp/private.gif" "$hold_keys/n1.png"
capture_one n1 >/dev/null
expect "two different keyed captures: both dropped" "$(state)" "0 0"

reset
body='<a href="https://example.org">example.org</a>Long public body'
jq -nc --arg b "$body" --argjson t "$t" '[{key:"browser",originalId:42,app:"Chromium",summary:"Public notification",body:"Long public body",rawBody:$b,ts:$t}]' > "$engine_live"
f=$(picture public)
h=$(jq -nc --arg b "$body" '["Chromium","Public notification",$b]' | picture_hash)
printf '%s\n' "$h" > "$hold_meta/${f##*/}.sha256"
ingest_engine >/dev/null
expect "browser notification matches its original body" "$(saved)" "1"

reset
long=$(printf 'x%.0s' $(seq 1 700))
jq -nc --arg b "$long" --argjson t "$t" '[{key:"long",originalId:42,app:"Test",summary:"Public notification",body:$b,ts:$t}]' > "$engine_live"
ingest_engine >/dev/null
printf '[]\n' > "$engine_live"
f=$(picture public)
h=$(jq -nc --arg b "$long" '["Test","Public notification",$b]' | picture_hash)
printf '%s\n' "$h" > "$hold_meta/${f##*/}.sha256"
bus_attach 42 "$t" "$f" >/dev/null
expect "late picture matches a long archived notification" "$(saved)" "1"

# Replacement requests invalidate waiting pictures even when they carry no picture.
reset
picture public >/dev/null
events=$(jq -nc --argjson t "$((t*1000000))" \
 '{type:"method_call",cookie:2,"timestamp-realtime":$t,sender:":1.7",
   interface:"org.freedesktop.Notifications",member:"Notify",
   payload:{type:"susssasa{sv}i",data:["Test",42,"","Secret","Synthetic private content",[],{},-1]}}' \
 | jq -nr --arg owner :1.5 --argjson max 4194304 -f "$lib/bus.jq")
expect "replacement without a picture announces the replaced id" "$events" $'REPL\t42'
mkdir -p "$tmp/scratch"
monitor=$$
exec 4<<< "$events"
with_lock() { "$@"; }
bus_loop "$$" "" "$tmp/scratch" 2>/dev/null
exec 4<&-
expect "replacement without a picture removes the old held picture" "$(saved) $(held)" "0 0"

reset
jq -nc --arg p "$tmp/private.gif" '{app:"Test",appIcon:$p,summary:"Verification notification",body:"[redacted]",image:$p,exec:$p}' > "$YANC_SRC_DIR/legacy-private.json"
ingest_file "$YANC_SRC_DIR/legacy-private.json" >/dev/null
expect "legacy redacted notification saves no pictures" "$(saved)" "0"
jq -nc --arg p "$tmp/public.gif" '{app:"Test",summary:"Public notification",body:"Public body",image:$p}' > "$YANC_SRC_DIR/legacy-public.json"
ingest_file "$YANC_SRC_DIR/legacy-public.json" >/dev/null
expect "legacy public notification saves its picture" "$(saved)" "1"

printf '\nRESULT  %d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
