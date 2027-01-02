
# Decide whether one picture belongs to exactly one checked notification.
def prefix($a; $b): $b | startswith($a);
def prefixes($a; $b): prefix($a; $b) or prefix($b; $a);
def near($s): (.timestamp | type) == "number" and .timestamp > 0
              and ((.timestamp / 1000) - $s | fabs) <= 30;

# History can shorten a long notification without changing its timestamp.
# Only use this for keyed captures, which are tied to the notification key.
def consistent($a; $b):
  ($a.oid == $b.oid)
  and (
    $a.view == $b.view
    or (
      $a.timestamp > 0 and $a.timestamp == $b.timestamp
      and $a.view[0] == $b.view[0]
      and prefixes($a.view[1]; $b.view[1])
      and prefixes($a.view[2]; $b.view[2])
    )
  );

.[0] as $all
| (if $mode == "key" then [$all[] | select(.key == $key)]
   else [$all[] | select(.oid == ($id | tonumber) and near($secs | tonumber))]
   end) as $selected
| if $mode == "select" then
    ([$selected[].key] | unique) as $keys
    | [$all[] | select(.key as $k | $keys | index($k))]
  elif $mode == "key" then
    if ($selected | length) == 0 then {action:"wait"}
    elif any($selected[]; .redacted) then {action:"redacted"}
    elif all($selected[]; . as $r | all($selected[]; . as $s | consistent($r; $s)))
      then {action:"match", key:$key}
    else {action:"drop"} end
  else
    ([$all[] | select(.key as $k | any($selected[]; .key == $k))] | group_by(.key)) as $groups
    | [$groups[] | . as $g
        | select(all($g[]; (.redacted | not) and .hash == $hash and .oid == ($id | tonumber)))
        | select(all($g[]; .view == $g[0].view and .timestamp == $g[0].timestamp))
      ] as $matches
    | if ($matches | length) > 1 then {action:"drop"}
      elif ($matches | length) == 1 then
        $matches[0] as $g
        | ([$g[] | select(.kind == "stored")]) as $stored
        | if $mode == "ingest" then
            if $g[0].key == $key then {action:"match",key:$key}
            else {action:"wait"} end
          elif ($stored | length) == 0 then {action:"wait"}
          elif any($stored[]; .image != "") then {action:"drop"}
          else {action:"match",key:$g[0].key}
          end
      elif any($selected[]; .redacted) then
        # A newer non-redacted revision may not have been written yet, but a
        # visible redacted revision must remove its held picture immediately.
        {action:"redacted"}
      elif ($selected | length) == 0 then {action:"wait"}
      elif any($groups[]; . as $g |
          (any($g[]; .hash == $hash)) and
          (any($g[]; .hash != $hash or .redacted))) then {action:"drop"}
      else {action:"wait"}
      end
  end
