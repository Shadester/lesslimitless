#!/usr/bin/env bash
# Draws the disk image background (660x400 points, with a @2x copy) into Resources/dmg/background.tiff.
# Run it only when the design changes; the result is committed. Needs ImageMagick (brew install imagemagick).
set -euo pipefail
cd "$(dirname "$0")/.."
FONT="/System/Library/Fonts/Avenir Next.ttc"
OUT=Resources/dmg
draw() { # $1 = scale, $2 = output
  local s=$1
  magick -size "$((660*s))x$((400*s))" gradient:'#fbfbfd-#e6e8f0' \
    -font "$FONT" -fill '#1d1d1f' -pointsize "$((22*s))" -gravity north -annotate "+0+$((34*s))" 'Drag Less Limitless to Applications' \
    -fill '#86868b' -pointsize "$((13*s))" -annotate "+0+$((70*s))" 'Then open it from Launchpad or the Applications folder' \
    -stroke '#a1a1a6' -strokewidth "$((3*s))" -fill none -gravity northwest \
    -draw "line $((268*s)),$((200*s)) $((392*s)),$((200*s))" \
    -draw "polyline $((378*s)),$((186*s)) $((394*s)),$((200*s)) $((378*s)),$((214*s))" \
    -alpha off "$2"
}
draw 1 "$OUT/background.png"
draw 2 "$OUT/background@2x.png"
# One TIFF with both sizes, so Finder picks the sharp one on a Retina display.
tiffutil -cathidpicheck "$OUT/background.png" "$OUT/background@2x.png" -out "$OUT/background.tiff"
rm "$OUT/background.png" "$OUT/background@2x.png"
