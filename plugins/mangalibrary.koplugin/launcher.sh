#!/bin/sh
# NickelMenu launches KOReader into the KomaHon screen directly.
# KOReader takes several seconds to start: say so, large, meanwhile.
KO=/mnt/onboard/.adds/koreader
"$KO/fbink" -q -c -m -M -S 3 "KomaHon" >/dev/null 2>&1 || "$KO/fbink" -q -c -m -M "KomaHon" >/dev/null 2>&1 || true
"$KO/fbink" -q -m -y 8 "Opening..." >/dev/null 2>&1 || true
export MANGA_LIBRARY_START=1
exec "$KO/koreader.sh"
