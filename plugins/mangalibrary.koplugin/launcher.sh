#!/bin/sh
# NickelMenu launches KOReader into the KomaHon screen directly.
# KOReader takes several seconds to start: show the logo meanwhile.
KO=/mnt/onboard/.adds/koreader
"$KO/fbink" -q -c -g "file=$KO/plugins/mangalibrary.koplugin/assets/sleep_logo.png,halign=CENTER,valign=CENTER" >/dev/null 2>&1 \
  || "$KO/fbink" -q -c -m -M "Opening KomaHon..." >/dev/null 2>&1 || true
export MANGA_LIBRARY_START=1
exec "$KO/koreader.sh"
