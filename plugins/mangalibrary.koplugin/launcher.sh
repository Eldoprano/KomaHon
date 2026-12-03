#!/bin/sh
# NickelMenu launches KOReader into the KomaHon screen directly.
# KOReader takes several seconds to start: say so, large, meanwhile.
KO=/mnt/onboard/.adds/koreader
FB="$KO/fbink"
# Title in the VEGGIE bitmap font (8x16 px per scale step): 80% of the screen
# width, centred by pixels both ways.
SIZES=$(tr "," "\n" </sys/class/graphics/fb0/virtual_size 2>/dev/null | sort -n)
W=$(echo "$SIZES" | head -n 1)
H=$(echo "$SIZES" | tail -n 1)
S=$(( ${W:-758} * 80 / 100 / 56 ))
[ "$S" -lt 3 ] && S=3
TOP=$(( (${H:-1024} - 16 * S) / 2 ))
"$FB" -q -c -m -y 0 -Y "$TOP" -F VEGGIE -S "$S" "KomaHon" >/dev/null 2>&1 || "$FB" -q -c -m -M "KomaHon" >/dev/null 2>&1 || true
"$FB" -q -m -y 0 -Y $(( TOP + 16 * S + 40 )) "Opening..." >/dev/null 2>&1 || true
export MANGA_LIBRARY_START=1
exec "$KO/koreader.sh"
