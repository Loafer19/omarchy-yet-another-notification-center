# shellcheck shell=bash
# History (archive.jsonl) and Trash (trash.jsonl): limits, moves, reads.
# Sourced by backend.sh.

prune() {
  load_runtime_limits
  local now limit
  now=$(now_ms)
  limit=$history_limit
  (( limit < 1 )) && limit=1
  prune_history "$now" "$limit" || return 1
  prune_trash "$now"
}

# History: one jq pass, in file order:
# - entries older than keepDays are dropped for good;
# - History keeps the newest displayLimit (and never more than maxItems);
#   the oldest overflow goes to Trash with trashedAt = NOW.
# Lines are tagged "A\t" (stay) / "T\t" (to Trash); compact JSON never
# contains a raw tab. If jq fails nothing is written.
prune_history() {
  local now=$1 limit=$2 cutoff tagged
  [[ -s $archive ]] || return 0
  cutoff=$(( now - keep_days * 86400000 ))
  tagged=$(jq -Rnr --argjson cutoff "$cutoff" --argjson limit "$limit" \
      --argjson max "$max_items" --argjson now "$now" '
    [inputs | fromjson? // empty | select((.timestamp // 0) >= $cutoff)] as $kept
    | ([$limit, $max] | min | if . < 0 then 0 else . end) as $cap
    | ([($kept | length) - $cap, 0] | max) as $drop
    | ($kept[:$drop][] | "T\t" + (. + {trashedAt: $now} | tojson)),
      ($kept[$drop:][] | "A\t" + tojson)
  ' "$archive" 2>/dev/null) || return 1
  # New History first, so a failed write changes nothing; then Trash.
  if ! printf '%s\n' "$tagged" | sed -n 's/^A\t//p' > "$archive.tmp"; then
    rm -f "$archive.tmp"; return 1
  fi
  if [[ $tagged == *$'T\t'* ]] \
      && ! printf '%s\n' "$tagged" | sed -n 's/^T\t//p' >> "$trash"; then
    rm -f "$archive.tmp"; return 1
  fi
  mv -f "$archive.tmp" "$archive" || { rm -f "$archive.tmp"; return 1; }
  return 0
}

# Trash: one jq pass keeps entries newer than trashDays and lists the keys
# that are gone (no kept entry with that key) so their pictures go too.
prune_trash() {
  local now=$1 cutoff tagged key
  [[ -s $trash ]] || return 0
  cutoff=$(( now - trash_days * 86400000 ))
  tagged=$(jq -Rnr --argjson cutoff "$cutoff" '
    [inputs | fromjson? // empty] as $all
    | ($all | map(select((.trashedAt // .timestamp // 0) >= $cutoff))) as $kept
    | ($kept | map(.key // empty | tostring) | unique) as $keep
    | ($kept[] | "A\t" + tojson),
      ($all | map(.key // empty | tostring) | unique - $keep | .[] | "D\t" + .)
  ' "$trash" 2>/dev/null) || return 1
  if ! printf '%s\n' "$tagged" | sed -n 's/^A\t//p' > "$trash.tmp" \
      || ! mv -f "$trash.tmp" "$trash"; then
    rm -f "$trash.tmp"; return 1
  fi
  while IFS= read -r key; do
    [[ -n $key ]] && drop_images "$key"
  done < <(printf '%s\n' "$tagged" | sed -n 's/^D\t//p')
  return 0
}

list_file() {
  local src=$1 limit
  limit=$(clamp_limit "${2:-200}")
  [[ -s $src ]] || { printf '[]\n'; return; }
  # Do not pipe through head: pipefail would append a second [] after a
  # successful array once the archive is larger than the display limit.
  jq -n --argjson n "$limit" '[inputs] | sort_by(.timestamp // 0) | reverse | .[:$n]' "$src" 2>/dev/null \
    || printf '[]\n'
}

cmd_list() { ensure_store; list_file "$archive" "${1:-200}"; }

cmd_trash_list() { ensure_store; list_file "$trash" "${1:-200}"; }

take_line() {
  local src=$1 key=$2
  jq -Rc --arg key "$key" 'fromjson? // empty | select(.key == $key)' "$src" 2>/dev/null | head -n 1
}

# Rewrite SRC without KEY. Returns 1 (SRC untouched) if jq or the write fails,
# so a failed write can never empty the file.
strip_key() {
  local src=$1 key=$2
  jq -Rc --arg key "$key" 'fromjson? // empty | select(.key != $key)' "$src" > "$src.tmp" 2>/dev/null \
    && mv -f "$src.tmp" "$src" && return 0
  rm -f "$src.tmp"
  return 1
}

# Each move writes the destination first and only then removes the source,
# and stops at the first failure: worst case an entry is in both lists,
# never in neither. Exit 2 = key not found, 1 = I/O failure.
dismiss_key() {
  local key=$1 line now
  line=$(take_line "$archive" "$key")
  [[ -n $line ]] || return 2
  now=$(now_ms)
  printf '%s\n' "$line" | jq -c --argjson trashedAt "$now" '. + {trashedAt: $trashedAt}' >> "$trash" || return 1
  strip_key "$archive" "$key"
}

restore_key() {
  local key=$1 line
  line=$(take_line "$trash" "$key")
  [[ -n $line ]] || return 2
  printf '%s\n' "$line" | jq -c 'del(.trashedAt)' >> "$archive" || return 1
  strip_key "$trash" "$key"
}

purge_key() {
  local key=$1
  have_key_in "$trash" "$key" || return 2
  strip_key "$trash" "$key" || return 1
  drop_images "$key"
}

clear_all() {
  local now
  now=$(now_ms)
  [[ -s $archive ]] || return 0
  jq -Rc --argjson trashedAt "$now" 'fromjson? // empty | objects | . + {trashedAt: $trashedAt}' \
    "$archive" > "$archive.trashing" 2>/dev/null || { rm -f "$archive.trashing"; return 1; }
  cat "$archive.trashing" >> "$trash" || { rm -f "$archive.trashing"; return 1; }
  rm -f "$archive.trashing"
  : > "$archive"
}

empty_trash() {
  local key keys
  keys=$(jq -Rr 'fromjson? // empty | .key // empty' "$trash" 2>/dev/null) || return 1
  : > "$trash" || return 1
  while IFS= read -r key; do
    [[ -n $key ]] || continue
    drop_images "$key"
  done <<< "$keys"
}

# One keyed change under the lock: VERB (dismiss, restore, purge) runs
# VERB_key KEY and reports DONE ("dismissed") or, when the key is not there,
# "not in WHERE".
keyed_cmd() {
  local verb=$1 done=$2 where=$3 key=${4:-} rc=0
  ensure_store
  valid_key "$key" || die "$verb needs a key"
  with_lock "${verb}_key" "$key" || rc=$?
  case $rc in
    0) printf '{"ok":true,"%s":%s}\n' "$done" "$(json_string "$key")" ;;
    2) die "not in $where" ;;
    *) die "cannot write $store" ;;
  esac
}

cmd_dismiss() { keyed_cmd dismiss dismissed history "${1:-}"; }
cmd_restore() { keyed_cmd restore restored trash "${1:-}"; }
cmd_purge() { keyed_cmd purge purged trash "${1:-}"; }

# Only the keys in a JSON array file (filtered History). Same write order as
# clear_all: Trash first, then History. Untouched lines are kept as they are.
clear_selected() {
  local input=$1 now tagged
  now=$(now_ms)
  [[ -s $archive ]] || return 0
  tagged=$(jq -Rnr --slurpfile selected "$input" --argjson trashedAt "$now" '
    (reduce $selected[0][] as $k ({}; .[$k] = true)) as $want
    | inputs
    | . as $line
    | (try fromjson catch null) as $e
    | if ($e | type) == "object"
         and ($e.key != null)
         and ($want[($e.key | tostring)] == true)
      then "T\t" + (($e + {trashedAt: $trashedAt}) | tojson)
      else "A\t" + $line
      end
  ' "$archive" 2>/dev/null) || return 1
  [[ $tagged == *$'T\t'* ]] || return 0
  if ! printf '%s\n' "$tagged" | sed -n 's/^A\t//p' > "$archive.tmp" \
      || ! printf '%s\n' "$tagged" | sed -n 's/^T\t//p' > "$archive.trashing"; then
    rm -f "$archive.tmp" "$archive.trashing"; return 1
  fi
  if ! cat "$archive.trashing" >> "$trash" || ! mv -f "$archive.tmp" "$archive"; then
    rm -f "$archive.tmp" "$archive.trashing"; return 1
  fi
  rm -f "$archive.trashing"
  return 0
}

cmd_clear() {
  ensure_store
  if [[ $# -eq 0 ]]; then
    with_lock clear_all || die "cannot write $store"
  elif [[ $# -eq 1 && $1 == --selected ]]; then
    local input
    input=$(mktemp "$store/clear.XXXXXX") || die "cannot write $store"
    if ! cat > "$input" || ! jq -se '
        length == 1 and (.[0] | type == "array"
          and all(.[]; type == "string" and test("^[A-Za-z0-9._+-]{1,128}$")))
      ' "$input" >/dev/null 2>&1; then
      rm -f "$input"
      die "clear --selected needs a JSON array of keys on stdin"
    fi
    if ! with_lock clear_selected "$input"; then
      rm -f "$input"
      die "cannot write $store"
    fi
    rm -f "$input"
  else
    die "unknown clear option"
  fi
  printf '{"ok":true,"cleared":true}\n'
}

cmd_empty_trash() {
  ensure_store
  with_lock empty_trash || die "cannot write $store"
  printf '{"ok":true,"emptied":true}\n'
}

cmd_seen() {
  ensure_store
  local stamp
  if [[ $# -gt 0 && -n ${1:-} ]]; then
    [[ ${1:-} =~ ^[0-9]{1,16}$ ]] || die "seen needs a millisecond stamp"
    printf '%s\n' "$1" > "$seen_file" || die "cannot write $seen_file"
    printf '{"ok":true,"seen":%s}\n' "$1"
    return
  fi
  stamp=$(cat "$seen_file" 2>/dev/null || echo 0)
  [[ $stamp =~ ^[0-9]+$ ]] || stamp=0
  printf '{"ok":true,"seen":%s}\n' "$stamp"
}

cmd_unread() {
  ensure_store
  local seen
  seen=$(cat "$seen_file" 2>/dev/null || echo 0)
  [[ $seen =~ ^[0-9]+$ ]] || seen=0
  printf '{"ok":true,"unread":%s}\n' \
    "$(jq -Rc --argjson seen "$seen" 'fromjson? // empty | select((.timestamp // 0) > $seen)' "$archive" 2>/dev/null \
      | grep -c . || echo 0)"
}
