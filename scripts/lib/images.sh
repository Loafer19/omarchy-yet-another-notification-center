# shellcheck shell=bash
# Picture copies in the store (images/KEY-SLOT.EXT): checked, size-capped,
# never followed outside a real file. Sourced by backend.sh.

copy_image() {
  local src=$1 key=$2 slot=$3
  valid_key "$key" || { printf '%s' ""; return; }
  case $slot in
    appIcon|image|preview) ;;
    *) printf '%s' ""; return ;;
  esac
  src=$(image_source "$src") || { printf '%s' ""; return; }
  command -v file >/dev/null 2>&1 || { printf '%s' ""; return; }
  store_image "$src" "$key" "$slot" || { printf '%s' ""; return; }
}

# The real path of picture SRC (a path or file:// URL), if it is a readable
# file and the path has no "..".
image_source() {
  local src=${1#file://}
  [[ $src == /* ]] || return 1
  [[ $src == *..* ]] && return 1
  src=$(realpath -e -- "$src" 2>/dev/null) || return 1
  [[ -f $src && -r $src ]] || return 1
  printf '%s' "$src"
}

# The extension for a picture's MIME type; fails for anything but an image.
image_ext() {
  case $1 in
    image/jpeg) printf '.jpg' ;;
    image/png) printf '.png' ;;
    image/webp) printf '.webp' ;;
    image/gif) printf '.gif' ;;
    *) return 1 ;;
  esac
}

# Largest picture the plugin will keep or show: a side in px and the pixels
# in all. A small file can still decode to a huge bitmap (a 5 MiB PNG of
# nothing but blue is 30000 x 30000), which the panel would then render.
image_max_side=8192
image_max_pixels=25000000

# Succeeds when picture FILE (jpeg, png, webp or gif) is within the limits
# above, read from its header without decoding it: magick identify -ping,
# or the header of a PNG or GIF when magick is missing (a jpeg or webp cannot
# be measured then and is not kept). Anything it cannot measure fails.
image_bounds_ok() {
  local f=$1 w h dims
  if command -v magick >/dev/null 2>&1; then
    dims=$(timeout 5 magick identify -ping -limit memory 64MiB -limit map 64MiB \
      -format '%w %h\n' -- "$f[0]" 2>/dev/null | head -n 1)
  else
    case $(head -c 8 -- "$f" 2>/dev/null | od -An -tx1 | tr -d ' \n') in
      89504e470d0a1a0a) dims=$(od -An -tu1 -j16 -N8 -- "$f" 2>/dev/null | awk '{ print $1 * 16777216 + $2 * 65536 + $3 * 256 + $4, $5 * 16777216 + $6 * 65536 + $7 * 256 + $8 }') ;;
      47494638*) dims=$(od -An -tu1 -j6 -N4 -- "$f" 2>/dev/null | awk '{ print $1 + $2 * 256, $3 + $4 * 256 }') ;;
    esac
  fi
  read -r w h <<< "${dims:-}"
  [[ $w =~ ^[1-9][0-9]{0,8}$ && $h =~ ^[1-9][0-9]{0,8}$ ]] || return 1
  (( w > 0 && h > 0 && w <= image_max_side && h <= image_max_side && w * h <= image_max_pixels ))
}

# Copies SRC (at most 5 MiB, an image) to images/KEY-SLOT.EXT and prints its
# file:// URL; previews are scaled down to 720 px when magick is there. An
# image over the pixel limits is not kept.
store_image() {
  local src=$1 key=$2 slot=$3 tmp dest ext
  tmp="$images/$key-$slot.tmp"
  if ! timeout 5 head -c 5242881 -- "$src" > "$tmp" 2>/dev/null \
      || (( $(stat -c%s -- "$tmp" 2>/dev/null || echo 0) > 5242880 )); then
    rm -f -- "$tmp"; return 1
  fi
  ext=$(image_ext "$(file -bL --mime-type -- "$tmp" 2>/dev/null || true)") \
    || { rm -f -- "$tmp"; return 1; }
  image_bounds_ok "$tmp" || { rm -f -- "$tmp"; return 1; }
  if [[ $slot == preview ]] && command -v magick >/dev/null 2>&1; then
    timeout 5 magick "$tmp" -auto-orient -resize '720x720>' -quality 82 "$tmp.resized" 2>/dev/null \
      && mv -f -- "$tmp.resized" "$tmp"
    rm -f -- "$tmp.resized"
  fi
  dest="$images/$key-$slot$ext"
  mv -f -- "$tmp" "$dest"
  printf 'file://%s' "$dest"
}

preview_source() {
  local action=$1 path
  if [[ $action == \[* ]]; then
    path=$(printf '%s' "$action" | jq -r --arg re '^(file://)?/[^"'"'"'\r\n]*\.(jpe?g|png|webp|gif)$' '
      if type == "array" then
        .[] | select(type == "string") | select(test($re; "i"))
      else empty end
    ' 2>/dev/null | head -n 1)
  else
    path=$(printf '%s' "$action" | grep -oiE "(file://)?/[^\"' ]*\.(jpe?g|png|webp|gif)" | head -n 1)
  fi
  path=${path#file://}
  [[ $path == /* && $path != *..* ]] || { printf '%s' ""; return; }
  printf '%s' "$path"
}

drop_images() {
  local key=$1
  valid_key "$key" || return 0
  rm -f -- "$images/$key-appIcon" "$images/$key-image" "$images/$key-preview"
  rm -f -- "$images/$key-appIcon."* "$images/$key-image."* "$images/$key-preview."*
  rm -f -- "$images/$key-appIcon.tmp" "$images/$key-image.tmp" "$images/$key-preview.tmp"
  rm -f -- "$images/$key-appIcon.tmp.resized" "$images/$key-image.tmp.resized" "$images/$key-preview.tmp.resized"
}

# A picture the panel already captured for KEY (capture), as file:// URL.
captured_image() {
  local key=$1 f
  valid_key "$key" || return 0
  for f in "$images/$key-image".png "$images/$key-image".jpg "$images/$key-image".webp "$images/$key-image".gif; do
    [[ -f $f && ! -L $f ]] && { printf 'file://%s' "$f"; return 0; }
  done
  return 0
}

# showPreview from settings.json (default on): off = no new picture copies.
previews_enabled() {
  (( previews )) || return 1
  [[ -f $settings_file ]] || return 0
  [[ $(jq -r 'if .showPreview == false then "off" else "on" end' "$settings_file" 2>/dev/null) != off ]]
}
