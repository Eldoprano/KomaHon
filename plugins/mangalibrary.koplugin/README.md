# Manga Library for KOReader

A Mihon/Tachiyomi-style manga app that runs inside KOReader. You browse
sources, keep a library with categories, download chapters as CBZ files and
read them in KOReader's own reader. It shares progress with Mihon forks
through SyncYomi or backup files, and it can use any Mihon extension through a
self-hosted Suwayomi server. It was built for a Kobo Glo (N613, 758x1024,
e-ink) and should run on any device that runs KOReader, but only the Kobo Glo
has been tested.

## Install

**Kobo with KOReader already installed.** Copy this folder to
`.adds/koreader/plugins/mangalibrary.koplugin/` on the Kobo. For a home-screen
entry, also copy [`kobo/nickelmenu`](kobo/nickelmenu) to `.adds/nm/manga-library`
(needs [NickelMenu](https://github.com/pgaskin/NickelMenu)). The entry
**Manga Library** starts KOReader straight into the app. The NickelMenu button
is labelled *Manga*.

**Kobo, first install.** `tools/package_manga.py` builds ready-to-extract
archives in `dist/kobo-manga/`: the plugin alone, an update archive
(plugin + NickelMenu entry), and a first-install bundle (official KOReader
release + NickelMenu + plugin). Place the official KOReader Kobo zip and
NickelMenu's `KoboRoot.tgz` in `dist/kobo-manga/` first; the script checks for
them. The script targets the Kobo Glo (firmware 4.x).

**Any other KOReader device.** Copy `mangalibrary.koplugin` into KOReader's
`plugins/` folder and restart KOReader. Open it from KOReader's top menu
(search tab → *Manga Library*), or bind the *Manga Library* gesture action.
By default it opens when KOReader starts (More → Settings).

Downloads go to `/mnt/onboard/Manga` (Kobo), `/mnt/us/manga` (Kindle),
`/mnt/ext1/Manga` (PocketBook), or KOReader's data folder; change it in
Settings.

## Tested on

- Kobo Glo N613 (real device).
- KOReader desktop emulator (SDL, 758x1024), with the automated suite in
  `tools/manga-tests/`.
- Live against a SyncYomi server and Suwayomi-Server v2.4.2373.
- Mihon/Komikku round trip (backup and SyncYomi) checked with Komikku running
  in Waydroid.

Not tested: other e-readers (Kindle, PocketBook, other Kobo models,
reMarkable) and KOReader on Android. The layout scales with the screen, but
nobody has looked at it there yet.

## Screenshots

Placeholder covers and pages; captured headlessly at 758x1024 and scaled down.

| | | | |
|---|---|---|---|
| ![Library](docs/screenshots/01-library.png) | ![Manga page](docs/screenshots/02-manga.png) | ![Updates](docs/screenshots/03-updates.png) | ![Extensions](docs/screenshots/04-browse-ext.png) |
| Library | Manga page | Updates | Browse → Extensions |
| ![Download queue](docs/screenshots/05-downloads.png) | ![Reader menu](docs/screenshots/06-reader-menu.png) | ![Chapter transition](docs/screenshots/07-reader-transition.png) | ![Settings](docs/screenshots/08-settings.png) |
| Download queue | Reader menu | Chapter transition | Settings |

## What it can do

- **Library**: cover grid or list, categories as tabs, unread and download
  badges, filter, sort, search, multi-select, *Update library*.
- **Continue reading**: a play button on each cover opens the next chapter.
- **Updates** (new chapters by day) and **History** (resume, remove,
  incognito mode).
- **Browse**: sources by language with Popular / Latest / Search and filters;
  **global search** across sources; **Extensions** to install sources;
  **Migrate** a manga to another source, keeping read chapters, categories
  and trackers.
- **Read online**: tapping a chapter opens it once its first pages are in;
  the rest arrive while you read. Such chapters are removed after a day
  unless you tap the download button. The download button keeps chapters.
- **Chapter filters**: unread, downloaded, bookmarked, and per manga which
  translation groups to show (synced with Mihon's scanlator filter).
- **Downloads**: queue with progress, pause/resume, reorder, cancel, retry;
  download ahead while reading; optional delete after reading. Partial
  downloads resume after a restart.
- **Reader**: KOReader's reader with left-to-right, right-to-left, vertical
  and webtoon modes per manga, double-tap zoom, a compact Mihon-style menu
  on centre tap, and a **chapter transition page** (tap for the next chapter).
- **Trackers**: AniList, MyAnimeList, Kitsu, MangaUpdates, Shikimori,
  Bangumi; progress is updated after reading. Setup: [TRACKING.md](TRACKING.md).
- **Mihon backups**: import and export `.tachibk` (Mihon, TachiyomiSY,
  Komikku).
- **SyncYomi sync**: automatic, on open, after reading, when Wi-Fi connects.
  Details: [SYNC.md](SYNC.md).
- **Settings import from a link or file**: SyncYomi key, tracker logins,
  servers and preferences, from a JSON file (template:
  `tools/config-template.json`) or a `.tachibk`. Shows what will change
  before applying; secrets are never displayed.
- **Send logs** (Settings → Send logs): uploads the end of KOReader's
  `crash.log` with the app and KOReader versions, device model, free memory
  and storage and recent download errors, and shows a short code
  (`KH-7Q4M`) to pass on to the developer. API keys, tokens, passwords and
  cookies are removed on the device first; only the developer can read the
  log, and it is deleted after 30 days. Asks for Wi-Fi only then. Needs a
  log server: set `log_url` in `buildconfig.local.lua` (see
  `buildconfig.lua`) when you make your own build.
- **Sources without a server**: MangaDex, WeebCentral and 34 bundled
  catalog sources (Lua ports of Keiyoushi extensions).
- **Self-hosted extension server**: a static folder of Lua sources with
  update notices. See [EXTENSION-SERVER.md](EXTENSION-SERVER.md).
- **Any Mihon extension through Suwayomi**: connect a Suwayomi server and its
  sources show up like local ones. A synced manga whose extension the server
  lacks installs that extension on demand. AVIF-only sources work through an
  optional AVIF-to-JPEG converter. See [SUWAYOMI.md](SUWAYOMI.md).
- **Offline-first**: Wi-Fi is only requested when something needs it;
  downloaded chapters open without a network; the queue waits for Wi-Fi.
- **Kobo**: NickelMenu entry and home button; *Kobo volume* merges chapters
  into one CBZ for Kobo's own reader.

## Not yet / ideas

- Komikku's built-in E-Hentai/ExHentai sources (ids 6901/6902) and
  TachiyomiSY merged entries have no extension, so they cannot be opened
  here. They are kept and synced back unchanged.
- The Kobo still boots into its own home screen; opening the app takes one
  tap on the NickelMenu entry.
- Covers are cached as files (library covers kept, small and grayscale
  unless *Colour covers* is on) but decoded again on each visit; no disk
  cache of decoded bitmaps.
- Reading online reopens the chapter when you reach pages that arrived
  after it opened (a short reload).
- Native Lua sources break when a site changes its markup or adds Cloudflare.
  The Suwayomi route is more robust.
- Untested on devices other than the Kobo Glo.

## More documentation

- [SYNC.md](SYNC.md): Mihon backups and SyncYomi.
- [SUWAYOMI.md](SUWAYOMI.md): running Suwayomi-Server for Mihon extensions.
- [EXTENSION-SERVER.md](EXTENSION-SERVER.md): hosting your own Lua
  extension server.
- [docs/EXTENSION-API.md](docs/EXTENSION-API.md): using the same server
  setup from other apps.
- [TRACKING.md](TRACKING.md): tracker setup.
- [CONTRACT.md](CONTRACT.md): source adapter and library data contracts.
- [AGENTS.md](AGENTS.md): notes for people and coding agents working on the
  code (layout, tests, packaging, gotchas).

## Licence and provenance

AGPL-3.0 (see `COPYING`), like KOReader. Source ports keep the Keiyoushi
Apache-2.0 attribution in `sources/NOTICE.md`. Icons: Material Design Icons
(Apache-2.0, `icons/LICENSE.txt`). CA bundle: Mozilla via curl (MPL-2.0).
No manga artwork or APK binaries are distributed.
