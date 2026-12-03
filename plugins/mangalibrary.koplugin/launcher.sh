#!/bin/sh
# NickelMenu launches KOReader into the KomaHon screen directly.
# KOReader takes several seconds to start: say so, large, meanwhile.
KO=/mnt/onboard/.adds/koreader
date > /mnt/onboard/komahon-launcher-started.txt 2>/dev/null
LOG=/tmp/komahon-launcher.log
FB="$KO/fbink"
# Title in the VEGGIE bitmap font, as large as the screen allows (7 letters of 8 px per scale step, 80% of the width).
W=$(tr "," "
" </sys/class/graphics/fb0/virtual_size 2>/dev/null | sort -n | head -n 1)
echo "W=$W" >"$LOG"
S=$(( ${W:-758} * 80 / 100 / 56 ))
[ "$S" -lt 3 ] && S=3
echo "S=$S" >>"$LOG"
"$FB" -q -c -m -M -F VEGGIE -S "$S" "KomaHon" >>"$LOG" 2>&1 || "$FB" -q -c -m -M "KomaHon" >>"$LOG" 2>&1 || true
"$FB" -q -m -y 8 "Opening..." >/dev/null 2>&1 || true
cp "$LOG" /mnt/onboard/komahon-launcher.log 2>/dev/null
export MANGA_LIBRARY_START=1
exec "$KO/koreader.sh"
