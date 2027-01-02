# shellcheck shell=bash
# Omarchy 4.5 (Omapager): notifications/live.json (on screen, oldest first)
# and notifications/history.json (closed, newest first). Rows carry key, app,
# appIcon (a theme name), summary, body, glyph, urgency and ts (seconds).
# Pictures are never persisted there: `bus` (bus.sh) saves them off the
# session bus as ID-SECONDS.png in the hold folder (tmpfs), and ingest hands
# each to its row by originalId; a picture saved under the row's key
# (`capture`) still works, and waits in the hold folder too. Sourced by
# backend.sh.

engine_live="$src_dir/live.json"
engine_history="$src_dir/history.json"

engine_files_present() {
  [[ -f $engine_history || -f $engine_live ]]
}

# Rows from FILE as compact JSON, oldest first. Anything but an array of
# objects with a valid key is skipped; oversized files are not parsed.
engine_rows() {
  local file=$1 order=$2 size
  [[ -s $file ]] || return 0
  is_under "$file" "$src_dir" || return 0
  size=$(stat -c%s -- "$file" 2>/dev/null || echo 0)
  (( size > 0 && size <= 4194304 )) || return 0
  jq -c --arg order "$order" '
    if type == "array" then . else [] end
    | map(select(type == "object" and (.key | type) == "string"
                 and (.key | test("^[A-Za-z0-9._+-]{1,128}$"))))
    | if $order == "newest-first" then reverse else . end
    | .[]
  ' "$file" 2>/dev/null || true
}

# What 4.5 shows for a secret-bearing notification (Store.js redacted()).
engine_redacted() {
  [[ $1 == "Verification notification" && $2 == "[redacted]" ]]
}

# Finish one new omapager entry (compact JSON with _exec): attach the picture
# saved off the bus (or captured under its key) and a screenshot preview from
# the click command, like 4.0; a redacted placeholder keeps no picture at all.
engine_finish() {
  local line=$1 key summary body exec image="" preview="" file_src oid secs bus staged hash="" action current
  key=$(jq -r '.key' <<< "$line" 2>/dev/null) || return 0
  summary=$(jq -r '.summary' <<< "$line" 2>/dev/null)
  body=$(jq -r '.body' <<< "$line" 2>/dev/null)
  oid=$(jq -r '.oid // 0' <<< "$line" 2>/dev/null)
  secs=$(jq -r '((.timestamp // 0) / 1000 | floor)' <<< "$line" 2>/dev/null)
  if [[ $oid =~ ^[0-9]+$ ]] && (( oid > 0 )) && ! engine_redacted "$summary" "$body"; then
    hash=$(jq -r '._content // empty' <<< "$line" 2>/dev/null | picture_hash)
    line=$(jq -c --arg h "$hash" '._pictureHash = $h' <<< "$line" 2>/dev/null)
  fi
  bus=$(bus_claim "$oid" "${secs:-0}" "$line")
  staged=$(held_capture "$key")
  action=$(picture_key_action "$key" "$line")
  if engine_redacted "$summary" "$body" || [[ $action == redacted ]]; then
    drop_images "$key"
    [[ -n $bus ]] && bus_delete "$bus"
    drop_staged "$key"
    hash=""
  elif [[ $action != match ]]; then
    [[ -n $bus ]] && bus_delete "$bus"
    drop_staged "$key"
    drop_images "$key"
    hash="refused"
  else
    if [[ -z $staged ]]; then staged=$bus; else [[ -n $bus ]] && bus_delete "$bus"; fi
    if [[ -n $staged ]] && valid_key "$key"; then
      copy_image "$staged" "$key" "image" > /dev/null
      drop_staged "$key"
      [[ $staged == "$bus" ]] && bus_delete "$bus"
    fi
    image=$(captured_image "$key")
    exec=$(jq -r '._exec // ""' <<< "$line" 2>/dev/null)
    if [[ -n $exec ]] && previews_enabled; then
      # The click command must still belong to this same notification revision.
      current=$({ engine_rows "$engine_history" newest-first; engine_rows "$engine_live" oldest-first; } \
        | jq -sc --arg k "$key" --arg e "$exec" '
          all(.[]; if .key == $k then
            ((.execArgv // "") | if type == "string" then . elif type == "array" then tojson else "" end) == $e
          else true end)' 2>/dev/null)
      if [[ $current == true && $(picture_key_action "$key" "$line") == match ]]; then
        file_src=$(preview_source "$exec")
        [[ -n $file_src ]] && preview=$(copy_image "$file_src" "$key" "preview")
      fi
    fi
  fi
  jq -c --arg image "$image" --arg preview "$preview" --arg hash "$hash" \
    'del(._exec, ._content, ._bodyLine, ._pictureHash)
     | .image = $image | .preview = $preview
     | if $hash != "" then .pictureHash = $hash else . end' \
    <<< "$line" 2>/dev/null || jq -c 'del(._exec, ._content, ._bodyLine, ._pictureHash)' <<< "$line"
}

# Where a picture staged under KEY waits: the hold folder, or captures/ in
# the store when an older version (or a caller) put it there. Prints the
# path of a regular file, or nothing.
staged_capture() {
  local key=$1 f
  valid_key "$key" || return 0
  for f in ${hold_keys:+"$hold_keys/$key.png"} "$captures/$key.png"; do
    [[ -f $f && ! -L $f ]] && { printf '%s' "$f"; return 0; }
  done
  return 0
}

# A picture held under KEY (hold folder only): what `capture` or the bus put
# there for a row that was not archived yet. Prints its path, or nothing.
held_capture() {
  local key=$1
  valid_key "$key" && [[ -n $hold_keys && -f $hold_keys/$key.png && ! -L $hold_keys/$key.png ]] || return 0
  printf '%s' "$hold_keys/$key.png"
}

# Whether a staged file is a regular image file of an accepted type.
staged_is_picture() {
  local f=$1
  [[ -f $f && ! -L $f ]] || return 1
  command -v file >/dev/null 2>&1 || return 1
  image_ext "$(file -bL --mime-type -- "$f" 2>/dev/null || true)" > /dev/null
}

drop_staged() {
  local key=$1
  valid_key "$key" || return 0
  [[ -n $hold_keys ]] && rm -f -- "$hold_keys/$key.png"
  rm -f -- "$captures/$key.png"
  return 0
}

# The archived or trashed row KEY, compact JSON; nothing if there is none.
stored_row() {
  local key=$1 file
  valid_key "$key" || return 0
  for file in "$archive" "$trash"; do
    have_key_in "$file" "$key" || continue
    jq -Rc --arg k "$key" 'fromjson? // empty | select(.key == $k)' "$file" 2>/dev/null | head -n 1
    return 0
  done
  return 0
}

# Keys archive, trash and the ledger hold, one JSON string per line.
engine_known_keys() {
  jq -Rc 'fromjson? // empty | .key // empty | strings' "$archive" "$trash" 2>/dev/null
  jq -Rc 'select(length > 0)' "$ledger" 2>/dev/null
  return 0
}

# Archive every row of live.json and history.json not seen before; print the
# new entries. Known = archive + trash + the ledger. The ledger is then the
# keys both files hold now, so it stays as small as they are.
ingest_engine() {
  local rows new line done_lines=""
  rows=$( { engine_rows "$engine_history" newest-first; engine_rows "$engine_live" oldest-first; } )
  if [[ -z $rows ]]; then
    : > "$ledger"
    bus_reconcile
    return 0
  fi
  new=$(printf '%s\n' "$rows" | jq -nc --slurpfile have <(engine_known_keys) \
      -f "$lib/omapager-rows.jq") || return 1
  if [[ -n $new ]]; then
    while IFS= read -r line; do
      [[ -n $line ]] || continue
      line=$(engine_finish "$line")
      [[ -n $line ]] && done_lines+=$line$'\n'
    done <<< "$new"
    new=${done_lines%$'\n'}
  fi
  if [[ -n $new ]]; then
    printf '%s\n' "$new" >> "$archive" || return 1
  fi
  if ! { printf '%s\n' "$rows" | jq -r '.key' > "$ledger.tmp" 2>/dev/null && mv -f "$ledger.tmp" "$ledger"; }; then
    rm -f "$ledger.tmp"
  fi
  picture_remove_redacted "$rows"
  [[ -n $new ]] && printf '%s\n' "$new"
  bus_reconcile
  return 0
}

# Discard staged captures for notifications that are now redacted.
picture_remove_redacted() {
  local key
  while IFS= read -r key; do
    valid_key "$key" || continue
    drop_staged "$key"
  done < <(printf '%s\n' "$1" | jq -r 'select(.summary == "Verification notification" and (.body == "[redacted]" or .bodyLine == "[redacted]")) | .key')
  return 0
}

# omapager: a picture staged under KEY (hold folder, or captures/KEY.png from
# an older version) is checked like any other copy. If KEY is archived
# already, redaction is decided now: a redacted placeholder never gets one,
# any other row gets the picture (and is printed). If KEY is not archived
# yet, the picture waits in the hold folder (tmpfs), never in the store,
# until ingest archives the row and decides; without a tmpfs it is dropped.
capture_one() {
  local key=$1 staged dest file patched="" row
  staged=$(staged_capture "$key")
  [[ -n $staged ]] || return 2
  # Not a picture: refused and deleted now, whether or not the row is there.
  if ! staged_is_picture "$staged"; then
    drop_staged "$key"
    return 3
  fi
  row=$(stored_row "$key")
  local action
  action=$(picture_key_action "$key")
  if [[ $action == redacted ]]; then
    drop_staged "$key"
    drop_images "$key"
    return 0
  fi
  if [[ $action == drop ]]; then
    drop_staged "$key"
    return 0
  fi
  if [[ -n $hold_keys && -f $hold_keys/$key.png && -f $captures/$key.png ]]      && ! cmp -s -- "$hold_keys/$key.png" "$captures/$key.png"; then
    drop_staged "$key"
    return 0
  fi
  if [[ -z $row ]]; then
    if [[ -n $hold_keys && $staged != "$hold_keys/$key.png" ]]; then
      mv -f -- "$staged" "$hold_keys/$key.png" || rm -f -- "$staged"
    elif [[ -z $hold_keys ]]; then
      rm -f -- "$staged"
    fi
    return 0
  fi
  if [[ $(jq -r '.summary == "Verification notification" and (.body == "[redacted]" or .bodyLine == "[redacted]")' <<< "$row" 2>/dev/null) == true ]]; then
    drop_staged "$key"
    drop_images "$key"
    return 0
  fi
  dest=$(copy_image "$staged" "$key" "image")
  drop_staged "$key"
  [[ -n $dest ]] || return 3
  for file in "$archive" "$trash"; do
    have_key_in "$file" "$key" || continue
    if ! { jq -Rc --arg k "$key" --arg d "$dest" 'fromjson? // empty
             | if .key == $k and ((.image // "") == "") then .image = $d else . end' "$file" > "$file.tmp" 2>/dev/null \
           && mv -f -- "$file.tmp" "$file"; }; then
      rm -f -- "$file.tmp"; return 1
    fi
    [[ $file == "$archive" ]] && patched=$(jq -Rc --arg k "$key" 'fromjson? // empty | select(.key == $k)' "$archive" 2>/dev/null | head -n 1)
  done
  [[ -n $patched ]] && printf '%s\n' "$patched"
  return 0
}

cmd_capture() {
  local key=${1:-} rc=0
  valid_key "$key" || die "capture needs a key"
  ensure_store
  mkdir -p "$captures" && chmod 700 "$captures" 2>/dev/null
  with_lock capture_one "$key" || rc=$?
  case $rc in
    0) ;;
    2) # A redacted row whose staged picture ingest already deleted: nothing to do.
       [[ $(stored_row "$key" | jq -r '.summary == "Verification notification" and .body == "[redacted]"' 2>/dev/null) == true ]] || die "nothing captured for $key" ;;
    3) die "not a picture" ;;
    *) die "cannot write $store" ;;
  esac
}

# omapager housekeeping: a capture nobody claimed (a toast that was never
# archived, e.g. silenced and ephemeral) is gone after a day. Pictures an
# older version left in captures/ before redaction was checked are moved to
# the hold folder now (dropped without a tmpfs), so none stays in the store.
prune_captures() {
  local f key
  if [[ -d $captures ]]; then
    rm -rf -- "$captures/bus"
    for f in "$captures"/.bus.*; do [[ -d $f && ! -L $f ]] && rm -rf -- "$f"; done
    for f in "$captures"/*.png; do
      if [[ -L $f ]]; then rm -f -- "$f"; continue; fi
      [[ -f $f ]] || continue
      key=$(basename -- "$f" .png)
      if valid_key "$key" && [[ -n $hold_keys ]]; then
        if [[ -e $hold_keys/$key.png ]] && ! cmp -s -- "$f" "$hold_keys/$key.png"; then
          drop_staged "$key"
          continue
        fi
        mv -f -- "$f" "$hold_keys/$key.png" 2>/dev/null || rm -f -- "$f"
      else
        rm -f -- "$f"
      fi
    done
  fi
  [[ -n $hold_keys && -d $hold_keys ]] && find "$hold_keys" -maxdepth 1 -type f -name '*.png' -mmin +1440 -delete 2>/dev/null
  prune_bus
  [[ -d $images ]] || return 0
  for f in "$images"/*-image.*; do
    [[ -f $f ]] || continue
    key=$(basename -- "$f"); key=${key%-image.*}
    valid_key "$key" || continue
    have_key "$key" && continue
    grep -qxF -- "$key" "$ledger" 2>/dev/null && continue
    [[ -n $(find "$f" -mmin +1440 2>/dev/null) ]] && drop_images "$key"
  done
  return 0
}
