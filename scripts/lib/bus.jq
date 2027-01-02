# busctl monitor --json=short -> picture events for backend.sh bus
# (scripts/lib/bus.sh). Each input line is ONE D-Bus message with typed
# arguments (busctl parses the wire format), so a notification's own text can
# never look like another message: a summary or body is a JSON string and
# stays one. Prints one tab-separated line per event:
#   PIC   SENDER COOKIE SECONDS W H ROWSTRIDE ALPHA BPS CHANNELS HEX
#   PATH  SENDER COOKIE SECONDS PATH   (the image-path hint, a local file)
#   ID    DESTINATION REPLY_COOKIE ID  (the server's answer to a Notify)
#   OWNER                              (org.freedesktop.Notifications changed hands)
# META carries the Notify content through the internal pipe; the helper hashes
# it immediately and keeps only that fingerprint on tmpfs to identify the
# notification revision. REPL invalidates held pictures when a call replaces
# an existing notification, even if the replacement has no picture. An inline picture is checked before anything is converted: 8 bits,
# 3 (RGB) or 4 (RGBA) channels, at most 4096 px a side, a rowstride that is
# the row plus a little padding, and a byte count that fits the rows and
# stays under $max; anything else is not a picture (its image-path hint may
# still be). Calls that are not Notify with the exact signature are ignored.
# Arguments: --arg owner :1.N (the server's unique name), --argjson max BYTES.

# The two hex digit characters (as codepoints) of each byte value, looked up
# and imploded once: join over a megabyte of pixels takes minutes.
[range(0; 256) | "0123456789abcdef" as $d | [($d[(. / 16 | floor):][:1], $d[(. % 16):][:1]) | explode[0]]] as $hx
|

def int: type == "number" and . == floor;

# [w,h,rowstride,alpha,bps,channels,bytes] -> that array with the bytes as
# hex, or empty when it is not a picture this plugin will convert.
def picture($max):
  select(type == "array" and length == 7)
  | . as [$w, $h, $rs, $alpha, $bps, $ch, $b]
  | select(($w | int) and ($h | int) and ($rs | int) and ($bps | int) and ($ch | int)
           and ($alpha | type) == "boolean" and ($b | type) == "array")
  | select($w >= 1 and $w <= 4096 and $h >= 1 and $h <= 4096 and $bps == 8)
  | select(($ch == 4 and $alpha) or ($ch == 3 and ($alpha | not)))
  | select($rs >= $w * $ch and $rs <= $w * $ch + 256 and $rs % $ch == 0)
  | select($rs * $h <= $max)
  | select(($b | length) >= $rs * ($h - 1) + $w * $ch and ($b | length) <= $rs * $h)
  | select($b | all(.[]; int and . >= 0 and . <= 255))
  | [$w, $h, $rs, $alpha, $bps, $ch, ([$b[] | $hx[.][]] | implode)];

def localpath:
  sub("^file://"; "")
  | select(startswith("/") and (contains("..") | not) and (test("[\\t\\n\\r\u0027\"]") | not) and length <= 1024);

# A hint's value when it is a variant of the wanted signature.
def hint($hints; $name; $sig): $hints[$name] | select(type == "object" and .type == $sig) | .data;

inputs | select(type == "object") | . as $m
| if $m.type == "method_call" and $m.interface == "org.freedesktop.Notifications" and $m.member == "Notify"
     and ($m.payload.type // "") == "susssasa{sv}i" and ($m.sender | type) == "string" and ($m.cookie | int) then
    ($m.payload.data[6]) as $hints
    | select($hints | type == "object")
    | (first(("image-data", "image_data", "icon_data") as $k | hint($hints; $k; "(iiibiiay)") | picture($max)) // null) as $pic
    | (first(("image-path", "image_path") as $k | hint($hints; $k; "s") | select(type == "string") | localpath) // null) as $path
    | ((($m["timestamp-realtime"] // 0) / 1000000) | floor) as $secs
    | (if ($m.payload.data[1] | int) and $m.payload.data[1] > 0
         then ["REPL", ($m.payload.data[1] | tostring)] else empty end),
      (if $pic != null or $path != null then
         ["META", $m.sender, ($m.cookie | tostring),
           ([$m.payload.data[0], $m.payload.data[3], $m.payload.data[4]]
            | map(if type == "string" then . else "" end)
            | .[0] = .[0][0:256] | .[1] = .[1][0:2048] | .[2] = .[2][0:32768]
            | tojson)]
       else empty end),
      (if $pic != null then ["PIC", $m.sender, ($m.cookie | tostring), ($secs | tostring)] + ($pic | map(tostring))
       elif $path != null then ["PATH", $m.sender, ($m.cookie | tostring), ($secs | tostring), $path]
       else empty end)
  elif $m.type == "method_return" and $m.sender == $owner and ($m.payload.type // "") == "u"
       and ($m.destination | type) == "string" and ($m.reply_cookie | int) and ($m.payload.data[0] | int) then
    ["ID", $m.destination, ($m.reply_cookie | tostring), ($m.payload.data[0] | tostring)]
  elif $m.type == "signal" and $m.member == "NameOwnerChanged" and $m.sender == "org.freedesktop.DBus"
       and ($m.payload.data[0] // "") == "org.freedesktop.Notifications" then
    ["OWNER"]
  else empty end
| @tsv
