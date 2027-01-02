# shellcheck shell=bash
# Authorization for persistent notification pictures. A bus picture carries
# the SHA-256 of the app, summary and body of its own Notify call; the ID and
# time alone never authorize it. Temporary comparison files stay on tmpfs.

picture_hash() {
  # stdin: one compact JSON array [app, summary, body], with a final newline.
  sha256sum | cut -d' ' -f1
}

picture_meta() {
  printf '%s/%s.sha256' "$hold_meta" "$(basename -- "$1")"
}

bus_remove() {
  local f
  for f in "$@"; do
    [[ -n $f ]] || continue
    rm -f -- "$f"
    [[ -n $hold_meta ]] && rm -f -- "$(picture_meta "$f")"
  done
  return 0
}

# Load every current and archived record into WORK/all.json. An unreadable
# source fails closed instead of authorizing a picture from an older row.
picture_load() {
  local work=$1 f size
  : > "$work/records" || return 1
  for f in "$archive" "$trash"; do
    [[ -e $f || -L $f ]] || continue
    [[ -f $f && -r $f ]] || return 1
    jq -Rnc --arg kind stored -f "$lib/picture-records.jq" "$f" >> "$work/records" 2>/dev/null || return 1
  done
  for f in "$engine_history" "$engine_live"; do
    [[ -e $f || -L $f ]] || continue
    [[ -f $f && -r $f ]] && is_under "$f" "$src_dir" || return 1
    [[ -s $f ]] || continue
    size=$(stat -c%s -- "$f" 2>/dev/null) || return 1
    (( size <= 4194304 )) || return 1
    jq -c 'if type == "array" then [.[] | select(type == "object" and (.key | type) == "string")]
            else error("not an array") end' "$f" > "$work/source" 2>/dev/null || return 1
    [[ $(jq -s length "$work/source") == 1 ]] || return 1
    jq -c '.[]' "$work/source" > "$work/source-lines" || return 1
    jq -Rnc --arg kind source -f "$lib/picture-records.jq" "$work/source-lines" >> "$work/records" 2>/dev/null || return 1
  done
  jq -sc . "$work/records" > "$work/all.json" 2>/dev/null
}

# Add the notification being ingested to the records.
picture_snapshot() {
  local work=$1 line=$2
  jq -c '
    {
      key: (.key // ""), kind: "snapshot", oid: (.oid // 0),
      timestamp: (.timestamp // 0),
      redacted: (.summary == "Verification notification" and (.body == "[redacted]" or .bodyLine == "[redacted]")),
      view: [(.app // ""), (.summary // ""), (.body // "")],
      content: (._content // ([(.app // ""), (.summary // ""), (.body // "")] | tojson)),
      hash: (._pictureHash // ""), image: ""
    }' <<< "$line" > "$work/snapshot" 2>/dev/null || return 1
  jq -c --slurpfile s "$work/snapshot" '. + $s' "$work/all.json" > "$work/next" || return 1
  mv -f -- "$work/next" "$work/all.json"
}

picture_query() {
  local work=$1 mode=$2 id=$3 secs=$4 key=$5 hash=$6
  jq -c -s --arg mode "$mode" --arg id "$id" --arg secs "$secs" --arg key "$key" --arg hash "$hash" \
    -f "$lib/picture-decision.jq" "$work/all.json" 2>/dev/null
}

picture_decide_in() {
  local work=$1 mode=$2 id=$3 secs=$4 key=$5 hash=$6 line=$7
  local result i=0 content
  local -a parts=()
  picture_load "$work" || return 1
  if [[ -n $line ]]; then picture_snapshot "$work" "$line" || return 1; fi
  if [[ $mode == key ]]; then
    picture_query "$work" key "$id" "$secs" "$key" "$hash"
    return
  fi
  picture_query "$work" select "$id" "$secs" "$key" "$hash" > "$work/selected" || return 1
  jq -r '[.[] | select(.hash == "" and (.redacted | not)) | .content] | unique[]' \
    "$work/selected" > "$work/contents" || return 1
  while IFS= read -r content; do
    printf '%s\n' "$content" > "$work/c$i"
    parts+=("$work/c$i")
    i=$((i + 1))
  done < "$work/contents"
  if (( i > 0 )); then
    sha256sum -- "${parts[@]}" > "$work/sums" || return 1
    paste -d '\t' <(cut -d' ' -f1 "$work/sums") "$work/contents" \
      | jq -Rn '[inputs | split("\t") | {(.[1:] | join("\t")): .[0]}] | add // {}' > "$work/hashes" || return 1
  else
    printf '{}\n' > "$work/hashes"
  fi
  jq -c --slurpfile h "$work/hashes" 'map(
    if .hash == "" and (.redacted | not) then .hash = ($h[0][.content] // "") else . end)' \
    "$work/selected" > "$work/all.json" || return 1
  result=$(picture_query "$work" "$mode" "$id" "$secs" "$key" "$hash") || return 1
  printf '%s\n' "$result"
}

# Decide MODE (attach, ingest, key). Prints a compact JSON decision.
picture_decision() {
  local mode=$1 id=$2 secs=$3 key=$4 hash=$5 line=""
  (( $# < 6 )) || line=$6
  local work result
  id=${id:-0}; secs=${secs:-0}
  if [[ -z $hold || ! $id =~ ^[0-9]+$ || ! $secs =~ ^[0-9]+$ ]]; then
    printf '{"action":"drop"}\n'; return 0
  fi
  work=$(mktemp -d "$hold/.match.XXXXXX") || { printf '{"action":"drop"}\n'; return 0; }
  result=$(picture_decide_in "$work" "$mode" "$id" "$secs" "$key" "$hash" "$line") || result=""
  rm -rf -- "$work"
  if [[ -n $result ]]; then printf '%s\n' "$result"; else printf '{"action":"drop"}\n'; fi
}

# Keyed capture check without temporary files: an already archived row can
# receive a capture even when no tmpfs is available.
picture_key_stream() {
  local f size
  for f in "$archive" "$trash"; do
    [[ -e $f || -L $f ]] || continue
    if [[ ! -f $f || ! -r $f ]]; then printf '{"invalid":true}\n'; continue; fi
    jq -Rnc --arg kind stored -f "$lib/picture-records.jq" "$f" 2>/dev/null || printf '{"invalid":true}\n'
  done
  for f in "$engine_history" "$engine_live"; do
    [[ -e $f || -L $f ]] || continue
    if [[ ! -f $f || ! -r $f ]] || ! is_under "$f" "$src_dir"; then printf '{"invalid":true}\n'; continue; fi
    [[ -s $f ]] || continue
    size=$(stat -c%s -- "$f" 2>/dev/null) || { printf '{"invalid":true}\n'; continue; }
    if (( size > 4194304 )); then printf '{"invalid":true}\n'; continue; fi
    jq -c -s 'if length == 1 and (.[0] | type) == "array"
               then .[0][] | select(type == "object" and (.key | type) == "string")
               else error("not an array") end' "$f" 2>/dev/null \
      | jq -Rnc --arg kind source -f "$lib/picture-records.jq" 2>/dev/null \
      || printf '{"invalid":true}\n'
  done
}

picture_key_action() {
  local key=$1 line=${2:-} result
  valid_key "$key" || { printf 'drop'; return 0; }
  result=$( {
      picture_key_stream
      if [[ -n $line ]]; then
        jq -c '{
          key:(.key // ""),kind:"snapshot",oid:(.oid // 0),timestamp:(.timestamp // 0),
          redacted:(.summary == "Verification notification" and (.body == "[redacted]" or .bodyLine == "[redacted]" or ._bodyLine == "[redacted]")),
          view:[(.app // ""),(.summary // ""),(.body // "")],content:"",hash:"",image:""
        }' <<< "$line"
      fi
     } | jq -rsc --arg key "$key" '
      def prefixes($a;$b): ($b|startswith($a)) or ($a|startswith($b));
      if any(.[]; .invalid == true) then "drop"
      else [.[] | select(.key == $key)] as $r
      | if ($r|length)==0 then "wait"
        elif any($r[]; .redacted) then "redacted"
        elif all($r[]; . as $a | all($r[]; . as $b |
          $a.oid == $b.oid and (
            $a.view == $b.view
            or ($a.timestamp > 0 and $a.timestamp == $b.timestamp
                and $a.view[0] == $b.view[0]
                and prefixes($a.view[1];$b.view[1])
                and prefixes($a.view[2];$b.view[2]))
          ))) then "match"
        else "drop" end
      end' 2>/dev/null)
  printf '%s' "${result:-drop}"
}
