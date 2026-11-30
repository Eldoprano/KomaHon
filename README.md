<p align="center">
  <img src="plugins/mangalibrary.koplugin/docs/logo.png" alt="KomaHon logo" width="200">
</p>

# KomaHon

A Mihon-style manga app for e-readers. KomaHon is a fork of
[KOReader](https://github.com/koreader/koreader) with a manga plugin built in:
browse sources, keep a library with categories, read online or download
chapters, and stay in sync with Mihon through SyncYomi or backup files.
Mihon extensions work through a self-hosted Suwayomi server.

Built on and tested with a Kobo Glo (N613, e-ink). It should run anywhere
KOReader runs, but nothing else has been tried yet.

| | | | |
|---|---|---|---|
| ![Library](plugins/mangalibrary.koplugin/docs/screenshots/01-library.png) | ![Manga page](plugins/mangalibrary.koplugin/docs/screenshots/02-manga.png) | ![Updates](plugins/mangalibrary.koplugin/docs/screenshots/03-updates.png) | ![Extensions](plugins/mangalibrary.koplugin/docs/screenshots/04-browse-ext.png) |
| Library | Manga page | Updates | Browse → Extensions |
| ![Download queue](plugins/mangalibrary.koplugin/docs/screenshots/05-downloads.png) | ![Reader menu](plugins/mangalibrary.koplugin/docs/screenshots/06-reader-menu.png) | ![Chapter transition](plugins/mangalibrary.koplugin/docs/screenshots/07-reader-transition.png) | ![Settings](plugins/mangalibrary.koplugin/docs/screenshots/08-settings.png) |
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
  Bangumi; progress is updated after reading. Setup: [TRACKING.md](plugins/mangalibrary.koplugin/TRACKING.md).
- **Mihon backups**: import and export `.tachibk` (Mihon, TachiyomiSY,
  Komikku).
- **SyncYomi sync**: automatic, on open, after reading, when Wi-Fi connects.
  Details: [SYNC.md](plugins/mangalibrary.koplugin/SYNC.md).
- **Settings import from a link or file**: SyncYomi key, tracker logins,
  servers and preferences, from a JSON file (template:
  `tools/config-template.json`) or a `.tachibk`. Shows what will change
  before applying; secrets are never displayed.
- **Send logs** (Settings → Send logs): uploads the end of KOReader's
  `crash.log` with the app and KOReader versions, device model, free memory
  and storage and recent download errors, and shows a short code
  (`KH-7Q4M`) to pass on to the developer. Removed on the device first: API
  keys, tokens, passwords, cookies, manga titles and ids, file names, URL
  paths, your server names, usernames, emails, IP and MAC addresses. The
  server keeps no IP address. Only the developer can read the log, and it
  is deleted after 30 days. Asks for Wi-Fi only then. Needs a
  log server: set `log_url` in `buildconfig.local.lua` (see
  `plugins/mangalibrary.koplugin/buildconfig.lua`) when you make your own build.
- **Sources without a server**: MangaDex, WeebCentral and 34 bundled
  catalog sources (Lua ports of Keiyoushi extensions).
- **Self-hosted extension server**: a static folder of Lua sources with
  update notices. See [EXTENSION-SERVER.md](plugins/mangalibrary.koplugin/EXTENSION-SERVER.md).
- **Any Mihon extension through Suwayomi**: connect a Suwayomi server and its
  sources show up like local ones. A synced manga whose extension the server
  lacks installs that extension on demand. AVIF-only sources work through an
  optional AVIF-to-JPEG converter. See [SUWAYOMI.md](plugins/mangalibrary.koplugin/SUWAYOMI.md).
- **Offline-first**: Wi-Fi is only requested when something needs it;
  downloaded chapters open without a network; the queue waits for Wi-Fi.
- **Kobo**: NickelMenu entry and home button.

## Install on a Kobo

KomaHon needs two free programs on the Kobo, and the steps below install
them too if they are missing:

- [KOReader](https://koreader.rocks), an open-source reading app for
  e-readers. KomaHon runs inside it.
- [NickelMenu](https://github.com/pgaskin/NickelMenu), which adds a menu to
  the Kobo's home screen. KomaHon's entry goes there.

Your books and the Kobo's own reading app stay as they are. Tested on a Kobo
Glo (N613, firmware 4.x).

### The easy way: let an agent do it

1. Charge the Kobo, plug it into your computer and tap **Connect** on its
   screen.
2. Open a coding agent that can run commands on your computer (Claude Code,
   for example) and paste:

   ```text
   Install KomaHon on my Kobo. Follow the "Install on a Kobo" section of
   https://github.com/Eldoprano/KomaHon (it also installs KOReader and
   NickelMenu if they are missing). If the Kobo isn't connected by USB yet,
   tell me how to connect it and wait. Back up its .adds folder and
   .kobo/Kobo/Kobo eReader.conf first, delete nothing else, and ask me
   before doing anything the README doesn't say.
   ```

3. When it is done, eject the Kobo and unplug it. Then go to
   [Open KomaHon](#open-komahon).

### By hand

1. **Connect the Kobo.** Charge it, plug it in by USB and tap **Connect** on
   its screen. Turn on hidden files in your file manager (`Ctrl+H` on Linux,
   `Cmd+Shift+.` on a Mac): the folders below start with a dot.
2. **Check the firmware and back up.** The third value in `.kobo/version`
   (commas between values) is the firmware version, like `4.38.21908`. If
   it starts with 5, stop here: KomaHon has only been tried on 4.x. Copy
   `.kobo/Kobo/Kobo eReader.conf` and the `.adds` folder, if there is one,
   to your computer.
3. **Download** from the [latest release](https://github.com/Eldoprano/KomaHon/releases/latest):
   - `KomaHon-…-kobo-full.zip` if the Kobo has no `.adds/koreader/` folder
     yet. It holds KOReader, NickelMenu and KomaHon.
   - `KomaHon-…-kobo-update.zip` if KOReader and NickelMenu are already
     there.
4. **Unzip it onto the Kobo**, at the top of the drive. Its `.adds` and
   `.kobo` folders merge with the ones already there; let it replace files
   when asked.
5. **Keep the Kobo from listing KOReader's files as books** (full zip only).
   Open `.kobo/Kobo/Kobo eReader.conf` in a plain-text editor. Under
   `[FeatureSettings]` (add that line at the end if it is missing), add the
   line below. If an `ExcludeSyncFolders` line is already there, leave it
   as it is instead.

   ```ini
   ExcludeSyncFolders=(\\.(?!kobo|adobe).+|([^.][^/]*/)+\\..+)
   ```

6. **Eject and unplug.** After the full zip, the Kobo installs NickelMenu
   and restarts by itself; leave it alone until it is back on the home
   screen.

To update KomaHon later, unzip the newest `kobo-update.zip` the same way.
Your library and settings stay on the Kobo.

### Open KomaHon

1. On the Kobo's home screen, tap **KomaHon** in the bottom bar (the book
   icon). This is NickelMenu's menu.
2. Tap **KomaHon** in the menu that opens. KOReader starts straight into the
   library. The first start takes a few seconds.
3. Turn on Wi-Fi when it asks, then go to **Browse** and pick a source
   (MangaDex works without any setup). Search for a title, add it to the
   library, and tap a chapter to read it.

To leave, use **More → KOReader file browser**, then KOReader's menu
(**☰ → Exit**) to get back to the Kobo's home screen.

**Other KOReader devices** (Kindle, PocketBook, Android): unzip
`KomaHon-…-plugin.zip` from the release into KOReader's `plugins/` folder
and restart KOReader. Open it from KOReader's top menu (search tab → **KomaHon**). Only
the Kobo Glo has been tested.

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

- [SYNC.md](plugins/mangalibrary.koplugin/SYNC.md): Mihon backups and SyncYomi.
- [SUWAYOMI.md](plugins/mangalibrary.koplugin/SUWAYOMI.md): running Suwayomi-Server for Mihon extensions.
- [EXTENSION-SERVER.md](plugins/mangalibrary.koplugin/EXTENSION-SERVER.md): hosting your own Lua
  extension server.
- [EXTENSION-API.md](plugins/mangalibrary.koplugin/docs/EXTENSION-API.md): using the same server setup
  from other apps.
- [TRACKING.md](plugins/mangalibrary.koplugin/TRACKING.md): tracker setup.
- [CONTRACT.md](plugins/mangalibrary.koplugin/CONTRACT.md): source adapter and library data contracts.
- [AGENTS.md](plugins/mangalibrary.koplugin/AGENTS.md): notes for people and coding agents working on
  the code (layout, tests, packaging, gotchas).

## Where things are

- **The app**: [`plugins/mangalibrary.koplugin/`](plugins/mangalibrary.koplugin/). Everything KomaHon does lives in this folder.
- **Tests and screenshot scenarios**: [`tools/manga-tests/`](tools/manga-tests/).
- **Server side** (Suwayomi units, JPEG proxy, extension updater, the *Send
  logs* endpoint): the separate komahon-backend repository.

## Branches

- `feat/manga-tachiyomi-ui`: KomaHon.
- `master`: upstream KOReader at the point the work started. Pull upstream
  changes into it and merge them over.

Changes to KOReader itself are kept small (the input loop survives a dead
USB-event helper; the power-off message sits at the bottom of the screen).
Everything else is in the plugin.

## Licence and provenance

AGPL-3.0 (see [COPYING](COPYING)), like KOReader. Source ports keep the Keiyoushi
Apache-2.0 attribution in [`sources/NOTICE.md`](plugins/mangalibrary.koplugin/sources/NOTICE.md). Icons: Material Design Icons
(Apache-2.0, `plugins/mangalibrary.koplugin/icons/LICENSE.txt`). CA bundle: Mozilla via curl (MPL-2.0).
No APK binaries are distributed; the only manga artwork is the cover thumbnails and one page in the screenshots.

KOReader's own README is in [README.KOReader.md](README.KOReader.md).

Named after Koma-chan.
