#!/bin/sh
# NickelMenu launches KOReader into the KomaHon screen directly.
# KOReader takes several seconds to start: say so meanwhile.
/mnt/onboard/.adds/koreader/fbink -q -c -m -M "Opening KomaHon..." >/dev/null 2>&1 || true
export MANGA_LIBRARY_START=1
exec /mnt/onboard/.adds/koreader/koreader.sh
