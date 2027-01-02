# shellcheck shell=bash
# omapager (Omarchy 4.5+): pictures of notifications, straight off the
# session bus. Omapager keeps no pictures in its files, and a bar widget
# plugin cannot reach the notification service (4.5 limits that to full-bar
# plugins), so `bus` watches the Notify calls with `busctl monitor --json=short`
# (one typed JSON object per message: text in a summary or body can never be
# taken for another message, see bus.jq) and saves each inline picture
# (image-data) or picture file (image-path)
# as ID-SECONDS.png in the hold folder (tmpfs, see common.sh), ID being the
# server's notification id. Nothing waits in the persistent store: whether a
# picture may be kept is known only once its row is archived, and a row that
# is never archived (or never matched) leaves nothing on disk.
# Ingest gives it to the archived row with that originalId (engine_finish);
# a row already archived gets it at once and is printed, like `capture`.
# Nothing but pictures is written; redacted secrets never keep one.
# Sourced by backend.sh.

bus_dir=${hold_bus:-}
bus_name=org.freedesktop.Notifications

# The unique name that owns org.freedesktop.Notifications, or nothing.
bus_owner() {
  dbus-send --session --print-reply=literal --dest=org.freedesktop.DBus /org/freedesktop/DBus \
    org.freedesktop.DBus.GetNameOwner "string:$bus_name" 2>/dev/null | tr -d ' \n'
}

# Limits for an inline picture (bus.jq checks them first; they are checked
# again here, on the numbers and on the file, before anything is decoded).
bus_max_side=4096        # px
bus_max_pad=256          # bytes a rowstride may add to the row
bus_max_bytes=4194304    # rows * rowstride

# Raw image-data hex (HEXFILE) -> PNG at OUT, at most 512 px. 8 bits per
# sample, 3 or 4 channels; a rowstride wider than the row is cropped off.
# Fails, writing nothing, for anything over the limits above or a hex file
# whose size does not fit the numbers.
bus_png() {
  local hex=$1 w=$2 h=$3 rs=$4 alpha=$5 bps=$6 ch=$7 out=$8 fmt sw hexsize
  [[ $w =~ ^[1-9][0-9]{0,4}$ && $h =~ ^[1-9][0-9]{0,4}$ && $rs =~ ^[1-9][0-9]{0,8}$ && $ch =~ ^[34]$ && $bps == 8 ]] || return 1
  (( w > 0 && h > 0 && w <= bus_max_side && h <= bus_max_side )) || return 1
  case $ch:$alpha in
    4:true) fmt=rgba ;;
    3:false) fmt=rgb ;;
    *) return 1 ;;
  esac
  (( rs >= w * ch && rs <= w * ch + bus_max_pad && rs % ch == 0 && rs * h <= bus_max_bytes )) || return 1
  # The hex is two characters a byte, no line ends: rows 0..h-2 in full and
  # the last row's pixels at least, never more than every row in full.
  [[ -f $hex && ! -L $hex ]] || return 1
  hexsize=$(stat -c%s -- "$hex" 2>/dev/null || echo 0)
  (( hexsize % 2 == 0 && hexsize >= 2 * (rs * (h - 1) + w * ch) && hexsize <= 2 * rs * h )) || return 1
  command -v magick >/dev/null 2>&1 || return 1
  sw=$(( rs / ch ))
  tr -cd '0-9a-f' < "$hex" | tr 'a-f' 'A-F' | basenc --base16 -d 2>/dev/null > "$hex.raw" || return 1
  (( $(stat -c%s -- "$hex.raw" 2>/dev/null || echo 0) * 2 == hexsize )) || return 1
  # The last row may stop at its pixels; pad it to a full stride.
  truncate -s $(( rs * h )) -- "$hex.raw" 2>/dev/null || return 1
  timeout 10 magick -limit area 64MP -limit memory 256MiB -limit map 256MiB \
    -size "${sw}x$h" -depth 8 "$fmt:$hex.raw" -crop "${w}x$h+0+0" +repage \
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
  image_ext "$(file -bL --mime-type -- "$out" 2>/dev/null || true)" >/dev/null || return 1
  image_bounds_ok "$out"
}

# Give the held bus picture ID-SECONDS.png to the archived row with that
# originalId (within 30 s of SECONDS) that has no picture yet; print the
# patched row. Not archived yet: leave it in the hold folder for ingest.
# A redacted row gets nothing, and its picture is deleted.
bus_attach() {
  local id=$1 secs=$2 file=$3 row key
  [[ -f $file && ! -L $file ]] || return 0
  row=$(jq -Rrc --argjson id "$id" --argjson s "$secs" 'fromjson? // empty
          | select((.oid // 0) == $id and ((.image // "") == "")
                   and (((.timestamp // 0) / 1000) - $s | fabs) <= 30)' \
          "$archive" "$trash" 2>/dev/null | tail -n 1)
  [[ -n $row ]] || return 0
  key=$(jq -r '.key // ""' <<< "$row" 2>/dev/null)
  valid_key "$key" || return 0
  if [[ $(jq -r '.summary == "Verification notification" and .body == "[redacted]"' <<< "$row" 2>/dev/null) == true ]]; then
    rm -f -- "$file"
    drop_images "$key"
    return 0
  fi
  if [[ -n $hold_keys ]] && mv -f -- "$file" "$hold_keys/$key.png"; then
    capture_one "$key" || true
  else
    rm -f -- "$file"
  fi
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
  [[ -n $bus_dir && -d $bus_dir ]] && find "$bus_dir" -maxdepth 1 -type f -mmin +10 -delete 2>/dev/null
  return 0
}

# Scratch limits: pictures waiting for the server's answer (a Notify whose
# reply never came is forgotten after bus_pending_ttl s), and bus/ itself.
bus_pending_max=16
bus_pending_ttl=60
bus_dir_max=64

# One entry of the pending list: its file goes now.
bus_forget() {
  local key=$1 rest
  rest=${pending[$key]:-}
  [[ -n $rest ]] && rm -f -- "$scratch/${rest#*|}.png"
  unset "pending[$key]"
  local -a keep=()
  local k
  for k in "${order[@]}"; do [[ $k == "$key" ]] || keep+=("$k"); done
  order=("${keep[@]}")
}

# Forget what is too old, then the oldest until the list fits.
bus_trim() {
  local now k since
  now=$(date +%s)
  for k in "${order[@]}"; do
    since=${pending[$k]%%|*}
    (( now - since > bus_pending_ttl )) && bus_forget "$k"
  done
  while (( ${#order[@]} > bus_pending_max )); do bus_forget "${order[0]}"; done
  # Anything else in scratch (a hex file whose line was dropped): gone after two minutes.
  find "$scratch" -maxdepth 1 -type f -mmin +2 -delete 2>/dev/null
  return 0
}

# bus/ keeps the newest bus_dir_max pictures.
bus_trim_dir() {
  local f
  [[ -n $bus_dir && -d $bus_dir ]] || return 0
  while IFS= read -r f; do rm -f -- "$bus_dir/$f"; done < <(
    find "$bus_dir" -maxdepth 1 -type f -name '[0-9]*-[0-9]*.png' -printf '%T@ %f\n' 2>/dev/null \
      | sort -rn | tail -n +"$(( bus_dir_max + 1 ))" | cut -d' ' -f2-)
  return 0
}

bus_loop() {
  local self=$1 parent=$2 scratch=$3 check=${YANC_WATCH_CHECK:-5}
  local -A pending=()
  local -a order=()
  local rc kind a b c d e f g h i j out now_parent id
  while true; do
    IFS=$'\t' read -r -t "$check" kind a b c d e f g h i j <&4; rc=$?
    if (( rc > 128 )); then
      now_parent=$(ps -o ppid= -p "$self" 2>/dev/null | tr -d ' ')
      [[ -n $parent && $now_parent != "$parent" ]] && exit 0
      kill -0 "$monitor" 2>/dev/null || return 1
      bus_trim
      continue
    fi
    (( rc == 0 )) || return 1
    case $kind in
      OWNER) return 0 ;;
      PIC|PATH)
        out=
        if [[ $a =~ ^:[0-9.]+$ && $b =~ ^[0-9]+$ && $c =~ ^[0-9]+$ ]]; then
          id="${a#:}-$b"
          out="$scratch/$id.png"
          # The same call again replaces the earlier picture; go first, the
          # file name is the same.
          bus_forget "$a $b"
          if previews_enabled; then
            if [[ $kind == PATH ]]; then
              bus_copy "$d" "$out" || rm -f -- "$out"
            elif [[ $j == "$scratch"/*.hex ]]; then
              bus_png "$j" "$d" "$e" "$f" "$g" "$h" "$i" "$out" || rm -f -- "$out"
            fi
          fi
        fi
        # The hex is spent, whatever came of it.
        [[ $kind == PIC && $j == "$scratch"/*.hex ]] && rm -f -- "$j" "$j.raw"
        if [[ -n $out && -s $out ]]; then
          pending["$a $b"]="$c|$id"
          order+=("$a $b")
        else
          [[ -n $out ]] && rm -f -- "$out"
        fi
        ;;
      ID)
        [[ $a =~ ^:[0-9.]+$ && $b =~ ^[0-9]+$ && $c =~ ^[0-9]+$ ]] || continue
        [[ -n ${pending["$a $b"]:-} ]] || continue
        id=${pending["$a $b"]#*|}
        out="$bus_dir/$c-${pending["$a $b"]%%|*}.png"
        if mv -f -- "$scratch/$id.png" "$out" 2>/dev/null; then
          with_lock bus_attach "$c" "${pending["$a $b"]%%|*}" "$out"
          bus_trim_dir
        fi
        unset 'pending["$a $b"]'
        local -a keep=()
        local k
        for k in "${order[@]}"; do [[ $k == "$a $b" ]] || keep+=("$k"); done
        order=("${keep[@]}")
        ;;
    esac
    bus_trim
  done
}

cmd_bus() {
  ensure_store
  command -v busctl >/dev/null 2>&1 || die "busctl (systemd) is not installed"
  command -v dbus-send >/dev/null 2>&1 || die "dbus-send is not installed"
  command -v jq >/dev/null 2>&1 || die "jq is not installed"
  local self=$BASHPID parent owner scratch
  # Pictures an older version left in the store before redaction was checked.
  rm -rf -- "$captures/bus"
  for scratch in "$captures"/.bus.*; do [[ -d $scratch && ! -L $scratch ]] && rm -rf -- "$scratch"; done
  [[ -n $hold ]] || die "no tmpfs for pictures (XDG_RUNTIME_DIR or /dev/shm)"
  local -a deathsig=() spool=(awk)
  # mawk reads a pipe in blocks and sits on a short line; interactive is its
  # line-at-a-time mode (gawk and the others do not need it)
  awk -W version 2>&1 | grep -q mawk && spool=(awk -W interactive)
  parent=$(ps -o ppid= -p "$self" 2>/dev/null | tr -d ' ')
  scratch=$(mktemp -d "$hold/.bus.XXXXXX") || die "cannot write $store"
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
    exec 3< <(exec "${deathsig[@]}" busctl --user monitor --json=short \
      --match="type='method_call',interface='$bus_name',member='Notify'" \
      --match="type='method_return',sender='$owner'" \
      --match="type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0='$bus_name'" 2>/dev/null)
    monitor=$!
    # jq checks every message (bus.jq); a memory cap keeps one huge message
    # from taking the machine with it: jq dies, the monitor is restarted.
    exec 4< <(
      ulimit -v 2097152 2>/dev/null
      "${deathsig[@]}" jq -nr --unbuffered --arg owner "$owner" --argjson max "$bus_max_bytes" -f "$lib/bus.jq" <&3 2>/dev/null \
        | SPOOL_DIR=$scratch "${deathsig[@]}" "${spool[@]}" -f "$lib/bus-spool.awk")
    parser=$!
    bus_loop "$self" "$parent" "$scratch" || sleep 1
    kill "$monitor" "$parser" 2>/dev/null
    exec 3<&- 4<&-
    rm -f -- "$scratch"/* 2>/dev/null
  done
}
