# Between bus.jq and the loop in bus.sh: a PIC line carries the picture's hex
# as its last field; it is written to dir/N.hex and the line goes on with the
# file name instead, so the loop reads short lines only. At most `files` hex
# files wait in dir at once (the loop deletes each as soon as it has used it):
# a picture that finds the dir full is dropped, not queued.
# Environment: SPOOL_DIR (scratch dir). Variables: files (default 8).
BEGIN {
  FS = OFS = "\t"
  dir = ENVIRON["SPOOL_DIR"]
  if (files == "") files = 8
  n = 0
}

function waiting(   cmd, c) {
  cmd = "ls -1 -- \"$SPOOL_DIR\" 2>/dev/null | grep -c '\\.hex$'"
  c = 0
  cmd | getline c
  close(cmd)
  return c + 0
}

$1 == "PIC" && NF == 11 {
  if (dir == "" || waiting() >= files) next
  n++
  f = dir "/" n ".hex"
  printf "%s", $11 > f
  close(f)
  print $1, $2, $3, $4, $5, $6, $7, $8, $9, $10, f
  fflush()
  next
}

$1 == "PIC" { next }

{ print; fflush() }
