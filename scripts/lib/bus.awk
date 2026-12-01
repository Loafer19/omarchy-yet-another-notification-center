# dbus-monitor output -> picture events for backend.sh bus (scripts/lib/bus.sh).
# Reads the monitor's text for Notify calls and the notification server's
# method returns, and prints one line per event (fields separated by tabs):
#   PIC   SENDER SERIAL SECONDS W H ROWSTRIDE ALPHA BPS CHANNELS HEXFILE
#   PATH  SENDER SERIAL SECONDS PATH   (the image-path hint, a local file)
#   ID    DESTINATION REPLY_SERIAL ID
#   OWNER                      (org.freedesktop.Notifications changed hands)
# Only pictures leave here: summary, body and the other hints are read past,
# never printed or written. Inline image data goes to HEXFILE (dir/N.hex) as
# the monitor's hex; anything over max bytes is dropped.
# Variables: dir (scratch directory), max (bytes, default 8 MiB).

function field(line, name,    m) {
  if (match(line, " " name "=[^ ;]*")) {
    m = substr(line, RSTART + length(name) + 2, RLENGTH - length(name) - 2)
    return m
  }
  return ""
}

function quoted(line,    a, b) {
  a = index(line, "\"")
  if (!a) return ""
  b = length(line)
  while (b > a && substr(line, b, 1) != "\"") b--
  return b > a ? substr(line, a + 1, b - a - 1) : ""
}

function reset() {
  call = 0; arg = -1; key = ""; want = ""; nums = 0; inbytes = 0; bytes = 0; toobig = 0
  img_ok = 0; img_path = ""; hexfile = ""
}

function finish(   ok) {
  if (call) {
    if (img_ok && !toobig && bytes > 0 && nw > 0 && nh > 0) {
      close(hexfile)
      printf "PIC\t%s\t%s\t%s\t%d\t%d\t%d\t%s\t%d\t%d\t%s\n", sender, serial, secs, nw, nh, nrs, nalpha, nbps, nch, hexfile
    } else {
      if (hexfile != "") { close(hexfile); system("rm -f -- '" hexfile "'") }
      if (img_path != "") printf "PATH\t%s\t%s\t%s\t%s\n", sender, serial, secs, img_path
    }
    fflush()
  }
  reset()
}

function localpath(p) {
  sub(/^file:\/\//, "", p)
  if (p !~ /^\// || p ~ /\.\./ || p ~ /[\t\n'"]/ || length(p) > 1024) return ""
  return p
}

BEGIN { if (max == "") max = 8388608; n = 0; reset(); ret = 0 }

/^(method call|method return|signal|error) / {
  finish()
  ret = 0
  if ($0 ~ /^method call / && $0 ~ /member=Notify$/ && $0 ~ /interface=org\.freedesktop\.Notifications;/) {
    call = 1
    sender = field($0, "sender"); serial = field($0, "serial")
    secs = field($0, "time"); sub(/\..*/, "", secs)
  } else if ($0 ~ /^method return /) {
    ret = 1; rdest = field($0, "destination"); rserial = field($0, "reply_serial")
  } else if ($0 ~ /^signal / && $0 ~ /member=NameOwnerChanged$/) {
    print "OWNER"; fflush()
  }
  next
}

ret {
  if ($1 == "uint32" && $2 ~ /^[0-9]+$/) { printf "ID\t%s\t%s\t%s\n", rdest, rserial, $2; fflush() }
  ret = 0
  next
}

!call { next }

# Top-level arguments sit three spaces in (their closing brackets too).
/^   [^ ]/ { c = substr($0, 4, 1); if (c != "]" && c != ")" && c != "}") arg++; next }

arg != 6 { next }

inbytes {
  if ($0 ~ /^ *\]$/) { inbytes = 0; next }
  if (toobig) next
  bytes += NF
  if (bytes > max) { toobig = 1; next }
  print $0 > hexfile
  next
}

/^         string "/ {
  key = quoted($0)
  if (key == "image-data" || key == "image_data" || key == "icon_data") {
    if (!img_ok) { want = "data"; nums = 0 }
  } else if (key == "image-path" || key == "image_path") {
    if ($0 ~ /variant/) img_path = localpath(quoted($0))
    else want = "path"
  } else want = ""
  next
}

want == "path" && /variant/ { img_path = localpath(quoted($0)); want = ""; next }

want == "data" && /(int32|boolean) / {
  v = $NF
  nums++
  if (nums == 1) nw = v + 0
  else if (nums == 2) nh = v + 0
  else if (nums == 3) nrs = v + 0
  else if (nums == 4) nalpha = v
  else if (nums == 5) nbps = v + 0
  else if (nums == 6) nch = v + 0
  next
}

want == "data" && /array of bytes \[$/ {
  if (nums == 6) {
    n++; hexfile = dir "/" n ".hex"; printf "" > hexfile
    inbytes = 1; bytes = 0; img_ok = 1
  }
  want = ""
  next
}

END { finish() }
