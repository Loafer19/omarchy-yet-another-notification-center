# shellcheck shell=bash
# omapager (Omarchy 4.5+): pictures of notifications, straight off the
# session bus. Omapager keeps no pictures in its files, and a bar widget
# plugin cannot reach the notification service (4.5 limits that to full-bar
# plugins), so `bus` watches the Notify calls with dbus-monitor and saves each
# inline picture (image-data) or picture file (image-path)
# as captures/bus/ID-SECONDS.png, ID being the server's notification id.
# Ingest gives it to the archived row with that originalId (engine_finish);
# a row already archived gets it at once and is printed, like `capture`.
# Nothing but pictures is written; redacted secrets never keep one.
# Sourced by backend.sh.

bus_dir="$captures/bus"
bus_name=org.freedesktop.Notifications

# The unique name that owns org.freedesktop.Notifications, or nothing.
bus_owner() {
  dbus-send --session --print-reply=literal --dest=org.freedesktop.DBus /org/freedesktop/DBus \
    org.freedesktop.DBus.GetNameOwner "string:$bus_name" 2>/dev/null | tr -d ' \n'
}

# Raw image-data hex (HEXFILE) -> PNG at OUT, at most 512 px. 8 bits per
# sample, 3 or 4 channels; a rowstride wider than the row is cropped off.
bus_png() {
  local hex=$1 w=$2 h=$3 rs=$4 alpha=$5 bps=$6 ch=$7 out=$8 fmt sw
  command -v magick >/dev/null 2>&1 || return 1
  (( bps == 8 && w > 0 && h > 0 && w <= 4096 && h <= 4096 )) || return 1
  case $ch:$alpha in
    4:true) fmt=rgba ;;
    3:false) fmt=rgb ;;
    *) return 1 ;;
  esac
  (( rs >= w * ch && rs % ch == 0 )) || return 1
  sw=$(( rs / ch ))
  tr -cd '0-9a-f' < "$hex" | tr 'a-f' 'A-F' | basenc --base16 -d 2>/dev/null > "$hex.raw" || return 1
  (( $(stat -c%s -- "$hex.raw" 2>/dev/null || echo 0) >= rs * (h - 1) + w * ch )) || return 1
  # The last row may stop at its pixels; pad it to a full stride.
  truncate -s $(( rs * h )) -- "$hex.raw" 2>/dev/null || return 1
  timeout 10 magick -size "${sw}x$h" -depth 8 "$fmt:$hex.raw" -crop "${w}x$h+0+0" +repage \
    -resize '512x512>' "png:$out" 2>/dev/null
}

# A picture file the sender named, copied now: browsers delete theirs.
bus_copy() {
  local src=$1 out=$2
  src=$(image_source "$src") || return 1
  [[ $src =~ ^/(proc|sys|dev)(/|$) ]] && return 1
  [[ $src =~ ^/(var/)?run(/|$) && ! $src =~ ^/run/user/[0-9]+/. ]] && return 1
  timeout 5 head -c 5242881 -- "$src" > "$out" 2>/dev/null || return 1
  (( $(stat -c%s -- "$out" 2>/dev/null || echo 0) <= 5242880 )) || return 1
  image_ext "$(file -bL --mime-type -- "$out" 2>/dev/null || true)" >/dev/null
}

# Give captures/bus/ID-SECONDS.png to the archived row with that originalId
# (within 30 s of SECONDS) that has no picture yet; print the patched row.
# Not archived yet: leave it for ingest.
bus_attach() {
  local id=$1 secs=$2 file=$3 key
  [[ -f $file ]] || return 0
  key=$(jq -Rr --argjson id "$id" --argjson s "$secs" 'fromjson? // empty
          | select((.oid // 0) == $id and ((.image // "") == "")
                   and (((.timestamp // 0) / 1000) - $s | fabs) <= 30) | .key' \
          "$archive" "$trash" 2>/dev/null | tail -n 1)
  valid_key "$key" || return 0
  mv -f -- "$file" "$captures/$key.png" || return 0
  capture_one "$key" || true
}

# For engine_finish: the bus picture of originalId ID near SECONDS, if any.
bus_claim() {
  local id=$1 secs=$2 f t
  [[ $id =~ ^[0-9]+$ ]] && (( id > 0 )) || return 0
  for f in "$bus_dir/$id"-*.png; do
    [[ -f $f && ! -L $f ]] || continue
    t=${f##*-}; t=${t%.png}
    [[ $t =~ ^[0-9]+$ ]] || continue
    (( t - secs <= 30 && secs - t <= 30 )) || continue
    printf '%s' "$f"
    return 0
  done
}

# A picture nobody claimed (a transient toast, a sender that never got an
# id) is gone after ten minutes.
prune_bus() {
  [[ -d $bus_dir ]] && find "$bus_dir" -maxdepth 1 -type f -mmin +10 -delete 2>/dev/null
  return 0
}

bus_loop() {
  local self=$1 parent=$2 scratch=$3 check=${YANC_WATCH_CHECK:-5}
  local -A pending=()
  local rc kind a b c d e f g h i j out now_parent
  while true; do
    IFS=$'\t' read -r -t "$check" kind a b c d e f g h i j <&4; rc=$?
    if (( rc > 128 )); then
      now_parent=$(ps -o ppid= -p "$self" 2>/dev/null | tr -d ' ')
      [[ -n $parent && $now_parent != "$parent" ]] && exit 0
      kill -0 "$monitor" 2>/dev/null || return 1
      continue
    fi
    (( rc == 0 )) || return 1
    case $kind in
      OWNER) return 0 ;;
      PIC|PATH)
        [[ $a =~ ^:[0-9.]+$ && $b =~ ^[0-9]+$ && $c =~ ^[0-9]+$ ]] || continue
        out="$scratch/${a#:}-$b.png"
        if previews_enabled; then
          if [[ $kind == PATH ]]; then
            bus_copy "$d" "$out" || rm -f -- "$out"
          elif [[ $j == "$scratch"/*.hex ]]; then
            bus_png "$j" "$d" "$e" "$f" "$g" "$h" "$i" "$out" || rm -f -- "$out"
          fi
        fi
        [[ $kind == PIC ]] && rm -f -- "$j" "$j.raw"
        [[ -s $out ]] && pending["$a $b"]="$c"
        ;;
      ID)
        [[ $a =~ ^:[0-9.]+$ && $b =~ ^[0-9]+$ && $c =~ ^[0-9]+$ ]] || continue
        [[ -n ${pending["$a $b"]:-} ]] || continue
        out="$bus_dir/$c-${pending["$a $b"]}.png"
        mv -f -- "$scratch/${a#:}-$b.png" "$out" 2>/dev/null || { unset 'pending["$a $b"]'; continue; }
        with_lock bus_attach "$c" "${pending["$a $b"]}" "$out"
        unset 'pending["$a $b"]'
        ;;
    esac
    # A call whose answer never came (the server refused it) is forgotten.
    (( ${#pending[@]} > 64 )) && pending=()
  done
}

cmd_bus() {
  ensure_store
  command -v dbus-monitor >/dev/null 2>&1 || die "dbus-monitor is not installed"
  command -v dbus-send >/dev/null 2>&1 || die "dbus-send is not installed"
  mkdir -p "$bus_dir" && chmod 700 "$captures" "$bus_dir" 2>/dev/null
  local self=$BASHPID parent owner scratch
  local -a deathsig=()
  parent=$(ps -o ppid= -p "$self" 2>/dev/null | tr -d ' ')
  scratch=$(mktemp -d "$captures/.bus.XXXXXX") || die "cannot write $store"
  if [[ -z ${YANC_NO_PDEATHSIG:-} ]] && command -v setpriv >/dev/null 2>&1 \
    && setpriv --pdeathsig TERM true 2>/dev/null; then
    deathsig=(setpriv --pdeathsig TERM --)
  fi
  trap 'kill "$monitor" "$parser" 2>/dev/null; rm -rf -- "$scratch"' EXIT
  trap 'exit 0' INT TERM
  while true; do
    owner=$(bus_owner)
    if [[ ! $owner =~ ^:[0-9.]+$ ]]; then
      sleep 2
      [[ -n $parent && $(ps -o ppid= -p "$self" 2>/dev/null | tr -d ' ') != "$parent" ]] && exit 0
      continue
    fi
    exec 3< <(exec "${deathsig[@]}" dbus-monitor --session \
      "type='method_call',interface='$bus_name',member='Notify'" \
      "type='method_return',sender='$owner'" \
      "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0='$bus_name'" 2>/dev/null)
    monitor=$!
    exec 4< <(exec "${deathsig[@]}" awk -v dir="$scratch" -f "$lib/bus.awk" <&3)
    parser=$!
    bus_loop "$self" "$parent" "$scratch" || sleep 1
    kill "$monitor" "$parser" 2>/dev/null
    exec 3<&- 4<&-
    rm -f -- "$scratch"/* 2>/dev/null
  done
}
