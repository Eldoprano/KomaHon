#!/bin/sh
# NickelMenu launches KOReader into the KomaHon screen directly.
# KOReader takes several seconds to start: say so, large, meanwhile.
KO=/mnt/onboard/.adds/koreader
FB="$KO/fbink"
# Title in the VEGGIE bitmap font, 80% of the screen width (7 letters of 8 px per scale step).
W=$(tr "," "\n" </sys/class/graphics/fb0/virtual_size 2>/dev/null | sort -n | head -n 1)
S=$(( ${W:-758} * 80 / 100 / 56 ))
[ "$S" -lt 3 ] && S=3
"$FB" -q -c -m -M -F VEGGIE -S "$S" "KomaHon" >/dev/null 2>&1 || "$FB" -q -c -m -M "KomaHon" >/dev/null 2>&1 || true
"$FB" -q -m -y 8 "Opening..." >/dev/null 2>&1 || true
export MANGA_LIBRARY_START=1
exec "$KO/koreader.sh"
