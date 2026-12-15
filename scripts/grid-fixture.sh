#!/bin/bash
# Builds the grid/gallery perf fixture: a flat folder of mixed files, the way a
# Downloads or camera-dump folder looks. Everything lives under /tmp/ocelot*;
# the folder is rebuilt from scratch on every run.
#
#   scripts/grid-fixture.sh                 # 30 000 files in /tmp/ocelot-grid
#   COUNT=10000 IMAGES=500 scripts/grid-fixture.sh /tmp/ocelot-grid-small
#
# COUNT   total number of files (images included), default 30000
# IMAGES  how many of them are real pictures (Quick Look thumbnails), default 3000
# FOLDERS subfolders on top (folders-first sorting), default 200
set -euo pipefail

ROOT="${1:-/tmp/ocelot-grid}"
COUNT="${COUNT:-30000}"
IMAGES="${IMAGES:-3000}"
FOLDERS="${FOLDERS:-200}"
# Real sizes on every 10th file: a column of zeros hides sorting and layout costs.
SIZED_EVERY=10

case "$ROOT" in
  /tmp/ocelot*) ;;
  *) echo "refused: the fixture root must be under /tmp/ocelot* ($ROOT)" >&2; exit 1 ;;
esac
if (( IMAGES > COUNT )); then echo "IMAGES ($IMAGES) exceeds COUNT ($COUNT)" >&2; exit 1; fi

if [[ -e "$ROOT" ]]; then
  target="$(realpath -q "$ROOT")" && case "$target" in
    /tmp/ocelot*|/private/tmp/ocelot*) rm -rf "$target" ;;
    *) echo "REFUSED: $target outside write zones" >&2; exit 1 ;;
  esac
fi
mkdir -p "$ROOT"
cd "$ROOT"
started=$SECONDS

# --- seed pictures: converted once from system images, then cloned (APFS clones cost no space)
seeds="$ROOT/.seeds"
mkdir -p "$seeds"
n=0
for heic in "/System/Library/Desktop Pictures/"*.heic; do
  [[ -f "$heic" ]] || continue
  sips -s format jpeg -Z 1600 "$heic" --out "$seeds/seed$n.jpg" >/dev/null 2>&1 && n=$((n + 1))
  (( n >= 4 )) && break
done
for icns in GenericDocumentIcon GenericApplicationIcon BookmarkIcon; do
  src="/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/$icns.icns"
  [[ -f "$src" ]] && sips -s format png -Z 512 "$src" --out "$seeds/seed$n.png" >/dev/null 2>&1 && n=$((n + 1))
done
seedFiles=("$seeds"/seed*)
if (( ${#seedFiles[@]} == 0 )) || [[ ! -f "${seedFiles[0]}" ]]; then
  echo "warning: no seed pictures could be made; images will be empty files" >&2
  seedFiles=()
fi

# --- pictures
for ((i = 1; i <= IMAGES; i++)); do
  if (( ${#seedFiles[@]} > 0 )); then
    seed="${seedFiles[$((i % ${#seedFiles[@]}))]}"
    ext="${seed##*.}"
    cp -c "$seed" "$(printf 'IMG_%05d.%s' "$i" "$ext")" 2>/dev/null || cp "$seed" "$(printf 'IMG_%05d.%s' "$i" "$ext")"
  else
    touch "$(printf 'IMG_%05d.jpg' "$i")"
  fi
done
rm -rf "$seeds"

# --- other files: mixed kinds, short and long names, Cyrillic, emoji, a decomposed é
others=$((COUNT - IMAGES))
awk -v n="$others" 'BEGIN {
  split("txt md json swift pdf csv log zip docx key heic mov", ext, " ")
  for (i = 1; i <= n; i++) {
    e = ext[(i % 12) + 1]
    if (i % 97 == 0)      name = sprintf("A rather long file name that wraps onto two lines in the grid %05d.%s", i, e)
    else if (i % 89 == 0) name = sprintf("Отчёт за квартал %05d.%s", i, e)
    else if (i % 83 == 0) name = sprintf("🎉 party %05d.%s", i, e)
    else if (i % 79 == 0) name = sprintf("cafe\xcc\x81 %05d.%s", i, e)
    else                  name = sprintf("file%05d.%s", i, e)
    printf "%s%c", name, 0
  }
}' | xargs -0 touch

# Sizes from a few bytes to a few hundred KB; empty pdf/zip/docx stay as hostile input for thumbnails.
find . -maxdepth 1 -type f -name 'file*' | awk -v every="$SIZED_EVERY" 'NR % every == 0' | while IFS= read -r f; do
  head -c $(( (RANDOM % 400 + 1) * 512 )) /dev/zero > "$f"
done

# --- folders on top
for ((i = 1; i <= FOLDERS; i++)); do mkdir "$(printf 'Folder %03d' "$i")"; done
for ((i = 1; i <= (FOLDERS < 20 ? FOLDERS : 20); i++)); do touch "$(printf 'Folder %03d' "$i")"/{a,b,c}.txt; done

total=$(find . -maxdepth 1 -mindepth 1 | wc -l | tr -d ' ')
echo "fixture ready: $ROOT — $total entries ($IMAGES pictures, $FOLDERS folders) in $((SECONDS - started)) s"
