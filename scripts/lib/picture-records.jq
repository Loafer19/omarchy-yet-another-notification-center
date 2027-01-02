
# Normalize notification records for picture authorization.
def txt: if . == null then "" elif type == "string" then . else tostring end;
def ms: (tonumber? // 0) | if type == "number" and . > 0 then (. * 1000 | round) else 0 end;
def redacted:
  .summary == "Verification notification" and (.body == "[redacted]" or .bodyLine == "[redacted]");
def oid($v): ($v // 0 | tonumber? // 0) | if type == "number" then . else 0 end;

inputs
| (try fromjson catch null)
| select(type == "object")
| . as $r
| (.summary | txt) as $summary
| (.body | txt) as $body
| (.app | txt) as $app
| (if $kind == "source" then
     (if ((.rawBody | txt) != "") then (.rawBody | txt) else $body end)
   else $body end) as $original
| {
    key: (.key | txt),
    kind: $kind,
    oid: (if $kind == "source" then oid(.originalId) else oid(.oid) end),
    timestamp: (if $kind == "source" then
                  ((.ts // 0 | ms) as $t | if $t > 0 then $t else (.closed_ts // 0 | ms) end)
                else ((.timestamp // 0) | tonumber? // 0) end),
    redacted: redacted,
    view: [$app[0:64], $summary[0:240], $body[0:500]],
    content: ([$app, $summary, $original] | tojson),
    hash: (if $kind == "stored" then (.pictureHash // "" | txt) else "" end),
    image: (.image // "" | txt)
  }
