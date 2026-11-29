# Manga Library for KOReader

A Mihon/Tachiyomi-style manga app that runs inside KOReader, built for e-ink:
Kobo (tested on the Glo N613 layout, 758×1024), and any other KOReader device
(Kindle, PocketBook, reMarkable, Android, Linux). Downloaded chapters are CBZ
files read with KOReader's reader (double-tap to zoom, right-to-left, webtoon).

## What you get

| Mihon screen | Here |
| --- | --- |
| **Library** | Cover grid or list, category tabs with counts, unread and downloaded badges, search, filter (downloaded, unread, started, bookmarked, completed), sort (A–Z, last read, last update, unread, total chapters, latest chapter, date added), 2–4 columns, long-press selection (change category, mark read/unread, download, delete downloads, remove), *Update library* with progress, random manga |
| **Updates** | New chapters grouped by day, download/read/mark read, selection |
| **History** | Recently read chapters, resume, remove, search, clear, incognito |
| **Browse → Sources** | Sources grouped by language, Popular / Latest / Search, filters, pinned and last used, global search across all sources, long-press a cover to add it to the library |
| **Browse → Extensions** | Install / update / uninstall sources: bundled native sources, Lua repositories, and real Mihon extensions through a Suwayomi server |
| **Browse → Migrate** | Move a manga to another source, keeping read chapters (by number), categories and trackers |
| **Manga page** | Cover, author, status, description, genres, *Add to library*, tracking, categories, per-manga reading mode, chapter list with read/bookmark/download state and dates, Start/Resume button, chapter filter/sort, selection (bookmark, mark read, mark previous as read, download, delete), download next 1/5/10/custom/unread/all |
| **Reader** | KOReader's reader with tap zones (left/right/centre menu), double-tap zoom, RTL, vertical, webtoon; last page marks the chapter read, chapter-end dialog with *Read next chapter*; a **Manga** menu (next/previous chapter, back to manga, mark read, bookmark, mode); gesture actions *Manga: next chapter* etc. |
| **Download queue** | Progress per chapter, pause/resume, move to top/bottom, cancel, cancel all, retry, retry all failed, clear |
| **Tracking** | AniList, MyAnimeList, Kitsu, MangaUpdates, Shikimori, Bangumi: bind, status, chapters, score; automatic progress update after reading (only goes up, sets reading/completed like Mihon) |
| **Backup / sync** | Create and restore Mihon-compatible `.tachibk` backups; SyncYomi sync (the self-hosted server Mihon forks use) |
| **More** | Downloaded only, incognito, download queue, categories, statistics, data and storage, settings, about, KOReader file browser, exit |

It opens on start: KOReader shows Manga Library when it starts
(Settings → *Open Manga Library when KOReader starts*). On Kobo the NickelMenu
entry **Manga Library** starts KOReader straight into it. Closing a chapter
returns to its manga page.

## Install

Copy `mangalibrary.koplugin` into KOReader's `plugins/` folder (on Kobo:
`.adds/koreader/plugins/`) and restart KOReader. For a first Kobo install
(KOReader + NickelMenu + this plugin), see `dist/kobo-manga/INSTALL-KOBO.md`.

## Sources and extensions

Mihon extensions are Android APKs; KOReader cannot run them. There are two ways
to get sources:

1. **Native sources** (no server needed). MangaDex and WeebCentral are built in;
   more are in Browse → Extensions (*Install*). They are Lua ports of the
   Keiyoushi extensions. A source may stop working when its website changes or
   blocks automated clients (Cloudflare); the extension list marks known cases.
2. **Suwayomi server** (all Mihon extensions). Run
   [Suwayomi-Server](https://github.com/Suwayomi/Suwayomi-Server) on a PC, NAS
   or VPS (see [SUWAYOMI.md](SUWAYOMI.md)), then Browse → Extensions → ⋮ →
   *Suwayomi server*. Install any Mihon extension from the Extensions tab; its
   sources appear in Browse, and downloads come through the server.

Lua repositories: Browse → Extensions → ⋮ → *Extension repositories* accepts an
`index.json` of `{id, name, lang, version, file, sha256}` entries; files are
checked against their SHA-256 before installing. Source format:
[CONTRACT.md](CONTRACT.md).

## Tracking, backup and sync

* Tracking setup per service: [TRACKING.md](TRACKING.md) (AniList and
  MyAnimeList need you to create a free API client once; Kitsu and
  MangaUpdates use your login).
* Backup and SyncYomi: [SYNC.md](SYNC.md). Put Mihon backups in `Mihon/` (or the
  download folder's `backups/`) on the device and choose *Restore backup*.
  Manga from sources not installed here are kept and can be migrated later.

## Moving your settings to the e-reader

Typing a SyncYomi API key or tracker tokens on an e-ink keyboard is painful.
Instead, put them in a file and give the e-reader a short link, or copy the
file over USB. In *More → Data and storage → Move settings to this device*:

* **Import settings from a link…** downloads the file (Wi-Fi is turned on,
  20 MB limit, `https://` only, plain `http://` only on your home network).
  The link can point to the file itself, or to a text file that holds just
  the link to it (followed once). Use the *raw* link: GitHub `blob` and
  Pastebin links are converted automatically.
* **Import from a file on this device** lists `mangalibrary-config*.json`,
  `mangalibrary-config*.txt` (a link) and `.tachibk` files in the backup
  folders and at `/mnt/onboard/mangalibrary-config.json`.
* **Export settings** writes `mangalibrary-config_<date>.json` to the
  download folder's `backups/`, to move settings between e-readers.

Before anything changes you see a list such as *SyncYomi:
https://host (API key ••••)*, *AniList: logged in*, *Library: 12 manga, 3
categories*, *Enable sources: Asura Scans*. Nothing is applied until you tap
*Apply*. Secrets are never shown.

Two kinds of file work:

1. **Our settings file** (template: `tools/config-template.json`):
   `{"mangalibrary_config": 1, "syncyomi": {"url", "api_key"}, "trackers":
   {"anilist": {"token"}, "mal": {...}, ...}, "extension_repos": [...],
   "suwayomi": {"url", "username", "password", "auth_mode"},
   "enabled_sources": ["asurascans", ...], "prefs": {"reader_mode": "rtl", ...}}`.
   Every part is optional. Unknown keys and invalid values are skipped and
   listed. A tracker may be just a token string (`"bangumi": "<token>"`).
2. **A Mihon / TachiyomiSY / Komikku backup** (`.tachibk`). The library,
   categories and read progress are restored like *Restore backup*, and the
   bundled sources those manga come from are enabled. With the backup option
   **App settings** the SyncYomi host and API key come along (TachiyomiSY and
   Komikku). With **Include private settings** also the tracker logins
   (AniList, MyAnimeList, Kitsu, MangaUpdates, Shikimori, Bangumi). Mihon's
   MyAnimeList and Shikimori tokens cannot be refreshed here, so log in again
   on the e-reader when they expire (the list shows the date).

Both files contain secrets. Upload them only somewhere private (an
unguessable path on your own site), and delete them after importing.

## Kobo notes

* Downloads go to `/mnt/onboard/Manga` (Kobo), `/mnt/us/manga` (Kindle),
  `/mnt/ext1/Manga` (PocketBook); change it in Settings.
* *Kobo volume* (manga page → download menu) still combines chapters into one
  CBZ for Kobo's own reader; use the NickelMenu entry **Import manga** afterwards.
* Wi-Fi is turned on when needed (KOReader asks). Downloads pause when KOReader
  exits and resume next time, keeping finished pages.

## Development

Deterministic tests use the official KOReader Linux runtime:

```sh
python3 tools/manga-tests/run.py /path/to/koreader-linux-x86_64/lib/koreader
```

Screenshots of every screen (headless): `tools/manga-tests/shot.lua` with a
scenario (e.g. `scenario_screens.lua`, `scenario_live.lua` for a live MangaDex
browse → download → read run, `scenario_reader.lua` for the reader loop).

## Licence and provenance

AGPL-3.0 (see `COPYING`), like KOReader. Source ports keep the Keiyoushi
Apache-2.0 attribution in `sources/NOTICE.md`. Icons: Material Design Icons
(Apache-2.0, `icons/LICENSE.txt`). CA bundle: Mozilla via curl (MPL-2.0).
No manga artwork or APK binaries are distributed.
