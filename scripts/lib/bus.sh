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

bus_picture_hash() {
  local meta hash=""
  [[ -n ${hold_meta:-} ]] || return 0
  meta="$hold_meta/${1##*/}.sha256"
  [[ -f $meta && ! -L $meta ]] && IFS= read -r hash < "$meta"
  [[ $hash =~ ^[0-9a-f]{64}$ ]] && printf '%s' "$hash"
  return 0
}

bus_delete() {
  local f
  for f in "$@"; do
    [[ -n $f ]] || continue
    rm -f -- "$f"
    [[ -n ${hold_meta:-} ]] && rm -f -- "$hold_meta/${f##*/}.sha256"
  done
  return 0
}

# Forget held pictures superseded by a replacement notification.
bus_invalidate() {
  local id=$1 f
  [[ -n $bus_dir && $id =~ ^[0-9]+$ ]] || return 0
  for f in "$bus_dir/$id"-*.png; do
    [[ -e $f || -L $f ]] || continue
    bus_delete "$f"
  done
  return 0
}

# Put a picture whose server ID just arrived into memory and try to attach it.
# Two unanswered pictures for one ID are ambiguous: keep neither.
bus_publish() {
  local id=$1 secs=$2 incoming=$3 hash=$4 f out count=0
  out="$bus_dir/$id-$secs.png"
  for f in "$bus_dir/$id"-*.png; do
    [[ -e $f || -L $f ]] && count=$((count + 1))
  done
  if (( count > 0 )); then
    bus_invalidate "$id"
    rm -f -- "$incoming"
    return 0
  fi
  [[ -n ${hold_meta:-} && $hash =~ ^[0-9a-f]{64}$ ]] || { rm -f -- "$incoming"; return 0; }
  if ! printf '%s\n' "$hash" > "$hold_meta/${out##*/}.sha256"; then
    bus_delete "$out"
    rm -f -- "$incoming"
    return 0
  fi
  if mv -f -- "$incoming" "$out" 2>/dev/null; then
    bus_attach "$id" "$secs" "$out"
    bus_trim_dir
  else
    bus_delete "$out"
    rm -f -- "$incoming"
  fi
}

# Attach a bus picture only to the one archived revision whose content is
# exactly that of the Notify call. No decision yet: leave it on tmpfs.
bus_attach() {
  local id=$1 secs=$2 file=$3 hash decision action key f dest count=0 patched=""
  [[ -f $file && ! -L $file ]] || { bus_delete "$file"; return 0; }
  hash=$(bus_picture_hash "$file")
  [[ -n $hash ]] || { bus_delete "$file"; return 0; }
  for f in "$bus_dir/$id"-*.png; do
    [[ -e $f || -L $f ]] && count=$((count + 1))
  done
  if (( count > 1 )); then bus_invalidate "$id"; bus_delete "$file"; return 0; fi
  decision=$(picture_decision attach "$id" "$secs" "" "$hash")
  action=$(jq -r '.action' <<< "$decision" 2>/dev/null)
  [[ $action == wait ]] && return 0
  if [[ $action != match ]]; then bus_delete "$file"; return 0; fi
  key=$(jq -r '.key // ""' <<< "$decision" 2>/dev/null)
  valid_key "$key" || { bus_delete "$file"; return 0; }
  # Never overwrite a picture already saved or staged for this key.
  if [[ -n $(captured_image "$key") || -n $(staged_capture "$key") ]]; then
    bus_delete "$file"
    return 0
  fi
  dest=$(copy_image "$file" "$key" image)
  bus_delete "$file"
  [[ -n $dest ]] || return 0
  for f in "$archive" "$trash"; do
    have_key_in "$f" "$key" || continue
    if ! { jq -Rc --arg k "$key" --arg d "$dest" 'fromjson? // empty
             | if .key == $k and ((.image // "") == "") then .image = $d else . end' "$f" > "$f.tmp" 2>/dev/null \
           && mv -f -- "$f.tmp" "$f"; }; then
      rm -f -- "$f.tmp"
      drop_images "$key"
      return 1
    fi
    [[ $f == "$archive" ]] && patched=$(jq -Rc --arg k "$key" 'fromjson? // empty | select(.key == $k)' "$archive" 2>/dev/null | head -n 1)
  done
  [[ -n $patched ]] && printf '%s\n' "$patched"
  return 0
}

# For engine_finish: only the picture of the exact notification being archived.
bus_claim() {
  local id=$1 secs=$2 line=${3:-} f t hash decision action
  local -a found=()
  [[ $id =~ ^[0-9]+$ ]] && (( id > 0 )) || return 0
  [[ -n $bus_dir ]] || return 0
  for f in "$bus_dir/$id"-*.png; do
    [[ -e $f || -L $f ]] || continue
    found+=("$f")
  done
  (( ${#found[@]} > 0 )) || return 0
  if (( ${#found[@]} > 1 )); then bus_delete "${found[@]}"; return 0; fi
  f=${found[0]}
  [[ -f $f && ! -L $f ]] || { bus_delete "$f"; return 0; }
  t=${f##*-}; t=${t%.png}
  hash=$(bus_picture_hash "$f")
  if [[ ! $t =~ ^[0-9]+$ || -z $hash || -z $line ]]; then bus_delete "$f"; return 0; fi
  decision=$(picture_decision ingest "$id" "$t" "$(jq -r '.key' <<< "$line")" "$hash" "$line")
  action=$(jq -r '.action' <<< "$decision" 2>/dev/null)
  case $action in
    match) printf '%s' "$f" ;;
    wait) ;;
    *) bus_delete "$f" ;;
  esac
  return 0
}

# Recheck held pictures after Omapager changes a notification, including an
# in-place replacement whose key was already archived.
bus_reconcile() {
  local f name id secs hash decision action
  [[ -n $bus_dir && -d $bus_dir ]] || return 0
  for f in "$bus_dir"/*.png; do
    [[ -e $f || -L $f ]] || continue
    name=${f##*/}
    id=${name%%-*}; secs=${name#*-}; secs=${secs%.png}
    hash=$(bus_picture_hash "$f")
    if [[ ! -f $f || -L $f || ! $id =~ ^[0-9]+$ || ! $secs =~ ^[0-9]+$ || -z $hash ]]; then
      bus_delete "$f"; continue
    fi
    decision=$(picture_decision attach "$id" "$secs" "" "$hash")
    action=$(jq -r '.action' <<< "$decision" 2>/dev/null)
    case $action in
      match) bus_attach "$id" "$secs" "$f" ;;
      wait) ;;
      *) bus_delete "$f" ;;
    esac
  done
  return 0
}

# A picture nobody claimed (a transient toast, a sender that never got an
# id) is gone after ten minutes.
prune_bus() {
  [[ -n $bus_dir && -d $bus_dir ]] && find "$bus_dir" -maxdepth 1 -type f -mmin +10 -delete 2>/dev/null
  if [[ -n ${hold_meta:-} && -d $hold_meta ]]; then
    local f name
    for f in "$hold_meta"/*.sha256; do
      [[ -e $f || -L $f ]] || continue
      name=${f##*/}; name=${name%.sha256}
      [[ -f $bus_dir/$name ]] || rm -f -- "$f"
    done
  fi
  [[ -n $hold ]] && find "$hold" -maxdepth 1 -type d -name '.match.*' -mmin +10 -exec rm -rf -- {} + 2>/dev/null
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
  unset "pending[$key]" "pending_hash[$key]"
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
  while IFS= read -r f; do bus_delete "$bus_dir/$f"; done < <(
    find "$bus_dir" -maxdepth 1 -type f -name '[0-9]*-[0-9]*.png' -printf '%T@ %f\n' 2>/dev/null \
      | sort -rn | tail -n +"$(( bus_dir_max + 1 ))" | cut -d' ' -f2-)
  return 0
}

bus_loop() {
  local self=$1 parent=$2 scratch=$3 check=${YANC_WATCH_CHECK:-5}
  local -A pending=() pending_hash=()
  local incoming_hash="" meta_call="" use_hash=""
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
      REPL)
        [[ $a =~ ^[0-9]+$ ]] || continue
        for out in "$bus_dir/$a"-*.png; do
          if [[ -e $out || -L $out ]]; then with_lock bus_invalidate "$a"; break; fi
        done
        continue
        ;;
      META)
        incoming_hash=""
        if [[ $a =~ ^:[0-9.]+$ && $b =~ ^[0-9]+$ ]] && [[ $(jq -sc 'length == 1 and (.[0] | type) == "array" and (.[0] | length) == 3' <<< "$c" 2>/dev/null) == true ]]; then
          incoming_hash=$(jq -c . <<< "$c" | picture_hash)
        fi
        meta_call="$a $b"
        continue
        ;;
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
        use_hash=""
        [[ $meta_call == "$a $b" ]] && use_hash=$incoming_hash
        incoming_hash=""; meta_call=""
        if [[ -n $out && -s $out ]]; then
          pending["$a $b"]="$c|$id"
          pending_hash["$a $b"]=$use_hash
          order+=("$a $b")
        else
          [[ -n $out ]] && rm -f -- "$out"
        fi
        ;;
      ID)
        [[ $a =~ ^:[0-9.]+$ && $b =~ ^[0-9]+$ && $c =~ ^[0-9]+$ ]] || continue
        [[ -n ${pending["$a $b"]:-} ]] || continue
        id=${pending["$a $b"]#*|}
        with_lock bus_publish "$c" "${pending["$a $b"]%%|*}" "$scratch/$id.png" "${pending_hash["$a $b"]:-}"
        unset 'pending["$a $b"]'
        unset 'pending_hash["$a $b"]'
        local -a keep=()
        local k
        for k in "${order[@]}"; do [[ $k == "$a $b" ]] || keep+=("$k"); done
        order=("${keep[@]}")
        ;;
    esac
    bus_trim
  done
}

# Pictures left while the monitor was stopped may have missed a replacement.
bus_clear_hold() {
  local f
  [[ -n $bus_dir && -d $bus_dir ]] || return 0
  for f in "$bus_dir"/*; do
    [[ -e $f || -L $f ]] || continue
    bus_delete "$f"
  done
  [[ -n ${hold_meta:-} ]] && find "$hold_meta" -maxdepth 1 -type f -delete 2>/dev/null
  return 0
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
    with_lock bus_clear_hold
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
