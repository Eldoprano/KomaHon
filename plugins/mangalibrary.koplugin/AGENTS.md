# Notes for coding agents

Practical notes for working on `mangalibrary.koplugin`. Read
[README.md](README.md) for what the plugin does and
[CONTRACT.md](CONTRACT.md) for the data and source contracts. Paths below are
relative to the repository root unless they start with a module name.

## Layout

Core (no UI widgets in these, so they load in plain LuaJIT tests):

| module | owns |
|---|---|
| `main.lua` | Thin KOReader plugin: menu entry, gesture actions, start-up hook. Re-created for every FileManager/ReaderUI. |
| `app.lua` | The `App` singleton for the whole KOReader process: library, categories, prefs, sources, queue, covers, jobs, screen stack, storage, sync triggers. |
| `async.lua` | Background jobs in forked subprocesses (`Async.run`). |
| `memory.lua`, `coldstore.lua` | Memory log and forks that free memory first; library data kept in its files until read. |
| `http.lua` | Bounded HTTPS transport with certificate and hostname checks (`cacert.pem`). See CONTRACT.md for the API. |
| `queue.lua`, `download.lua`, `zip.lua` | Persistent download queue (one worker fork), page checkpoints, atomic CBZ writing. |
| `libraryfile.lua` | Stable, readable chapter CBZ paths (`LibraryFile.plan`, used by `download.lua`). |
| `covercache.lua` | Async cover downloads into `cache/mangalibrary-covers`. Covers of a server's manga come from the source's own site when the server tells where they are (the KomaHon gate's `/komahon/v1/covers`), from the server otherwise. |
| `directhosts.lua` | Sites that refuse downloads straight from this reader (pages in `download.lua`, covers in `covercache.lua`): after two failures in a row they are left alone for a few hours and the server is used at once. Kept in `cache/mangalibrary-direct-hosts`, because downloads run in separate processes. |
| `reading.lua` | Bridge to KOReader's reader: open chapter, history, mark read, transition page, back to manga page. `reader.lua` configures the opened reader (tap zones, direction, zoom, dragging a zoomed or width-fitted page, KOReader's status bar, dog-ear and flipping icon hidden). Fit and rotation: a manga's own `entry.reader_fit`/`reader_rotate`, else the `reader_fit`/`reader_rotate` prefs (`Reading.fit`, `Reading.rotated`). |
| `suwayomi.lua` | Suwayomi-Server GraphQL client and source adapter: every source is a Mihon extension on a Suwayomi server. `Suwayomi.config(settings)` says which server: the reader's own, else the KomaHon server from `buildconfig.lua` (`cfg.shared = true`). |
| `extensions.lua` | Extension manager: keeps the server's source, installed-extension and repo lists in the settings and its whole extension list in `cache/mangalibrary-extensions.bin` (Browse works offline; `ensureList` reads it from the server when needed), names a numeric Mihon source id from that list (`nameForId`), makes the source adapters, installs and updates extensions on the server. |
| `removedsources.lua`, `mihonmap.lua` | The Lua sources KomaHon used to ship (MangaDex, WeebCentral, 34 catalog sources) are gone. Their names and Mihon id mapping stay, so library manga from them are kept, shown as "Source not available", migrated, and still go through backups and sync unchanged. |
| `backup.lua`, `protobuf.lua`, `gzip.lua` | Mihon `.tachibk` format, library mapping, Mihon source ids. |
| `sync.lua` | SyncYomi v1/v2 client and merge rules. |
| `configimport.lua`, `tokenfile.lua` | Settings import from a link/file, token files. A settings file at the top of the Kobo is offered when KomaHon opens; its `backup` names a Mihon backup restored with it. |
| `logreport.lua` | *Send logs*: crash.log tail, secret redaction (reuses `configimport.lua`'s export), device facts, upload; the server (komahon-backend) returns a `KH-XXXX` code. `revision.txt` is filled by `git archive` (export-subst) and `tools/package_manga.py`. |
| `sleepscreen.lua` | The "Sleep screen" setting: wraps KOReader's `Screensaver:setup` while KomaHon is in use (page, logo, name, text; NSFW manga never stay on screen). Images in `assets/`, built by `tools/make_sleep_assets.py`. |
| `keepawake.lua` | The "Finish downloads before sleeping" setting: wraps KOReader's sleep cover handlers so a cover close waits (online, queue busy, at most 30 min); the power button, the Sleep gesture and auto-suspend are not touched. |
| `buildconfig.lua` | Build settings: the servers KomaHon uses out of the box (`suwayomi_url`, the KomaHon server; `log_url`; `login_url`). These public names are in git on purpose. For a build with other servers, put your values in the untracked `buildconfig.local.lua`, which wins. |
| `trackers/` | AniList, MAL, Kitsu, MangaUpdates, Shikimori, Bangumi; `trackers/init.lua` is the registry. `trackers/relay.lua` is the phone login (QR code) client for komahon-backend's login relay (`login_url` in `buildconfig.local.lua`); see TRACKING.md. |

UI (`ui/`): `kit.lua` is the immediate-mode UI kit; every other file is one
screen (`library`, `updates`, `history`, `browse`, `source`, `globalsearch`,
`migrate`, `manga`, `downloads`, `more`, `options` (settings pages, the
Suwayomi server and Extension repos pages),
`categories`, `stats`, `backup`, `tracking`, `tracker_login`, `transition`,
`readermenu`). Screens are opened with `app:open(name, args)` and
`app:showTab(id)`.

Other places: `kobo/` (NickelMenu entry and icon), `launcher.sh` (sets
`MANGA_LIBRARY_START=1`), `tools/manga-tests/` (tests and screenshot
scenarios), `tools/package_manga.py` (Kobo archives). Server-side pieces
(Suwayomi units, the gate in front of the KomaHon server, JPEG proxy,
extension updater, the *Send logs* endpoint) live in the separate
komahon-backend repository.

## Running the tests

The suite runs against an extracted official KOReader Linux runtime. On the
author's machine that is `~/Projects/koreader-refs/runtime/lib/koreader`.

```sh
python3 tools/manga-tests/run.py ~/Projects/koreader-refs/runtime/lib/koreader
```

`run.py` runs each `tools/manga-tests/<name>.lua` in its own process (45 s
limit each), with `SDL_VIDEODRIVER=dummy`, `MANGA_REPO` and
`MANGA_LIBRARY_SUWAYOMI_URL=https://komahon.example.org` set, plus Python
cross-checks (`backup_check.py` decodes exported backups independently,
`download_zip.py` checks CBZs). It prints `[tests] <name>` before each test.

One test:

```sh
REPO=~/Projects/koreader
cd ~/Projects/koreader-refs/runtime/lib/koreader
MANGA_REPO=$REPO SDL_VIDEODRIVER=dummy MANGA_LIBRARY_SUWAYOMI_URL=https://komahon.example.org \
  ./luajit -lsetupkoenv $REPO/tools/manga-tests/ui.lua $REPO
```

Always set `MANGA_LIBRARY_SUWAYOMI_URL` when running a test by hand: without
it the app's default server is the real KomaHon server from `buildconfig.lua`,
and a test must never talk to that. Tests mock the server (`example.org`
names); a test that needs a source that loads uses the stubs of
`tools/manga-tests/fakesources.lua`.

The `launch` test also needs `MANGA_LIBRARY_START=1`.

Environment variables the plugin reads:

- `MANGA_LIBRARY_SYNC_JOBS=1`: `Async.run` runs jobs inline instead of
  forking. Use it in tests that need job results synchronously.
- `MANGA_LIBRARY_OFFLINE_OK=1`: `App:isOnline()` returns true, so nothing
  asks for Wi-Fi.
- `MANGA_LIBRARY_START=1`: open the Library tab on start (set by the
  NickelMenu launcher).
- `MANGA_LIBRARY_LOGIN_URL`: phone login relay address, wins over
  `login_url` in the build config (`http://127.0.0.1…` is allowed for tests).
- `MANGA_LIBRARY_SUWAYOMI_URL`: the default Suwayomi server, wins over
  `suwayomi_url` in the build config (`none`: no default server).
- `MANGA_LIBRARY_CONFIG_FILE`: where the settings file offered at start is
  looked for, instead of `/mnt/onboard/mangalibrary-config.json`
  (`App:offerSettingsFile`, `tools/manga-tests/settings_file.lua`).

Live tests are not part of `run.py` and need network or servers. Read each
file's header first: `sync_live.lua`, `suwayomi_live.lua`,
`trackers_live.lua`, `logreport_live.lua` (uploads one
test log to the real log server), `relay_e2e.py` (phone login against a temp
local PocketBase with komahon-backend's relay hooks; see TRACKING.md).

## Headless screenshots

```sh
cd ~/Projects/koreader-refs/runtime/lib/koreader
EMULATE_READER_W=758 EMULATE_READER_H=1024 SDL_VIDEODRIVER=dummy \
  ./luajit -lsetupkoenv $REPO/tools/manga-tests/shot.lua $REPO $REPO/tools/manga-tests/scenario_screens.lua
```

- `shot.lua` loads the plugin, runs the scenario, and the scenario calls
  `shot(name)`. PNGs go to `tools/manga-tests/shots/` (untracked).
- Scenarios: `scenario_screens.lua` (all main screens, synthetic library),
  `scenario_reader.lua` (reader loop, transition page, reader menu),
  `scenario_phone_login.lua` (phone login screens; set `MANGA_LIBRARY_LOGIN_URL`),
  `scenario_backup.lua`, `scenario_tracking.lua`,
  `scenario_ext.lua` (Extensions tab, Extension repos and Suwayomi pages on
  the KomaHon server and on an own server, a manga whose source is gone and
  the Migrate list for those, the extensions question after a restore),
  `scenario_readme.lua` (README shots with real covers),
  `scenario_sleep.lua` (each sleep screen choice and the NSFW override),
  `scenario_open.lua` (the "Opening chapter" card, the page browser grid,
  the Extensions tab and the Extension repos page),
  `scenario_storage.lua` (Downloads and storage with a device and an SD card).
- `shot.lua` sets a made-up default server (`komahon.example.org`) and puts
  a small source, extension and repo list in the settings, as if the device
  had been online once; `SRC` is the source id the scenarios' manga use.
- `shot.lua` clears `settings/mangalibrary.lua`,
  `settings/mangalibrary-chapters/` and `settings/mangalibrary-library/` in
  the runtime directory and uses `/tmp/mangalibrary-shot`. If another agent
  may be using the same runtime, copy the runtime directory and run there.
- Look at the PNGs; a scenario that "passes" can still render a wrong page.
- Screenshots for docs: SFW titles only, no real server names, no file
  paths with user names (set `download_dir` first). All of
  `docs/screenshots/` comes from `scenario_readme.lua`, which uses real MangaDex
  covers and one real page: run `python3 tools/manga-tests/readme_assets.py`
  first. The artwork stays in `~/.cache/komahon-readme/`, never in the repo;
  only the rendered (grayscale) screenshots are committed.

## Packaging and installing on a Kobo

Back up the device first. The plugin's state lives in
`.adds/koreader/settings/`: `mangalibrary.lua` (prefs, queue, sync state,
tracker logins), `mangalibrary-library/` (one file per manga),
`mangalibrary-chapters/`, and
`mangalibrary-sync-foreign.lua` (synced manga from sources this device cannot
open). Copy the whole `settings/` folder.

```sh
KOBO=/media/$USER/KOBOeReader            # the mounted Kobo
cp -a "$KOBO/.adds/koreader/settings" ~/kobo-settings-$(date +%F-%H%M)

tmp=$(mktemp -d)
git archive HEAD plugins/mangalibrary.koplugin | tar -x -C "$tmp"
rsync -rt --modify-window=1 --delete \
  "$tmp/plugins/mangalibrary.koplugin/" "$KOBO/.adds/koreader/plugins/mangalibrary.koplugin/"
# git archive leaves out the untracked build settings, if you have any:
cp plugins/mangalibrary.koplugin/buildconfig.local.lua "$KOBO/.adds/koreader/plugins/mangalibrary.koplugin/" 2>/dev/null || true
cp plugins/mangalibrary.koplugin/kobo/nickelmenu "$KOBO/.adds/nm/manga-library"
sync
```

- `git archive HEAD` ships only committed files. Commit first (or ask), or
  you install an older version than the one you tested.
- `-rt` instead of `-a`: the Kobo drive is FAT, which has no owners or
  permissions.
- KOReader must be closed while files change (eject, then start it again).
- `tools/package_manga.py` builds the zip archives in `dist/kobo-manga/`
  (needs the official KOReader Kobo zip and NickelMenu's `KoboRoot.tgz`
  there). It zips every file in the plugin folder, untracked ones too.
- `tools/install_kobo_manga.py` and `tools/update_kobo_manga.py` were
  written for one specific device and an older layout (fixed SD card name,
  old backup folders). Read them before running anything.

## Design rules and gotchas

**Background jobs fork.** `Async.run(fn, on_done, on_error)` runs `fn` in a
child process (`ffiutil.runInSubProcess`); the result comes back through
`string.buffer` serialization. So:

- Changes the child makes to tables (library entries, settings, caches) do
  not reach the parent. Return data and apply it in `on_done`.
- Return plain data: no functions, cdata, userdata or metatables.
- Inside a job use `app.http_direct`. `app.http` forks again per request
  (Trapper) and is for code on the UI thread.
- At most `Async.MAX_RUNNING` (2) children at once; each fork copies a large
  process, and a 256 MB Kobo runs out of memory with more.

**The library table is shared.** `app.library` is the same table the
download queue (`Queue.new{ library = ... }`) and open screens hold. Never
assign a new table to `app.library`; change entries in place.
`App:applySynced` shows the pattern: merge synced data into the existing
entry objects.

**Storage** (`app.lua`; check the current code, it was being reworked when
this was written): one file per manga in `settings/mangalibrary-library/`
(named by md5 of the key), chapter lists in `settings/mangalibrary-chapters/`,
everything else in `settings/mangalibrary.lua`. Writes are coalesced
(2 s) and forced on KOReader's FlushSettings and when leaving the reader.
The coalesced write runs in 50 ms slices (`App:_flushSlice`) so a big save
does not freeze the UI; `App:flush()` writes everything at once. A sync
sends back only the manga it changed (`App.syncSnapshot`/`syncDiff` in the
job, `applySynced` with `opts`), so it writes only those. Of each manga only
the fields the sync changed are taken over (`opts.fields`): the job works on
a copy from when it started, and what happened here meanwhile is newer.

- `app:save(entry)`: that manga changed (progress, read marks).
- `app:saveSettings()`: prefs, queue, sync state and other settings.
- `app:save()` with no entry: unknown change; every manga is re-serialised,
  only changed files are written. Slow on a Kobo with a big library; prefer
  `save(entry)`.
- A chapter list is rewritten when `entry.chapters` is a different table
  from the last saved one (identity check). Assign a new list rather than
  editing the old one in place.

**Memory** (`memory.lua`, `coldstore.lua`). A Kobo Clara has 248 MiB and no
swap, and a forked child copies whatever Lua memory it marks, so the
library is kept small:

- `app.entry_saved[key]` is a hash of the library file's text, not the text.
- `entry.mihon` holds its small fields. The large ones (`chapter_meta`,
  `unknown_hex`, `history`, `fp`) are read from the manga's file when
  something indexes them and dropped again after the file was written.
  `pairs(entry.mihon)` does not show them while they are dropped.
- `entry.chapters` reads the chapter file (a few recent lists are kept).
  `rawget(entry, "chapters")` is nil for such an entry. Assigning a list
  holds it until the next flush wrote it. Do not keep a list in a cache
  that outlives the screen; keep `app.store:gen(entry)` to notice changes.
- `App:unreadCount`/`readCount` count once per manga. Code that walks
  every manga's list at each repaint makes all lists stay in memory.
- `App:warmLibrary()` turns every entry into a plain table with all of its
  data. Call it in a job that serialises entries or returns them (the sync
  does); `App:coolLibrary()` undoes it.
- Fork with `Memory.fork` (it frees caches when memory is short and tries
  once more after a failure). `Memory.log(where)` writes the memory line.

**Preloading** (`App:preloadNext`, pref `download_ahead`: `"auto"`, 0 or 1-5 chapters): queue items with `preload = true`,
started from `Reading.onReaderReady` (when a chapter opens), dropped by
`App:cancelPreloads` when the reader closes the manga, except the chapter
right after the one read. Each run logs at INFO what it queued or why it
queued nothing (`mangalibrary: preload after …`). Their download records carry `preloaded` and
`expires` (`App:pruneTemporary` removes them).

**Reading online**: the queue item carries `start_page` (the saved page);
`Download.nextPage` fetches that page, the next, the one before, then
forward, then the rest. `Stream` writes the page the reader is on to `.want`
on every turn. The page grid rebuilds the preview first when pages arrived.
Moving downloads to another place: `App:planMove` / `App:moveStep` (one file
per step, stored paths follow each file).

**Kit UI is immediate mode.** A screen's `build()` appends draw ops and hit
rectangles; `refresh()` rebuilds everything. Hit-testing walks the list
backwards, so a hit added later wins over an earlier one that overlaps.
Add overlays (buttons on covers, dialogs) after what they cover.

**Going back reuses the drawn page.** A screen with `keep_on_push = true`
(library, updates, history, more, downloads, manga) keeps its draw ops when
another screen is pushed over it, and `App:_show` shows them again without
`build()` when `App:uiGen()` is unchanged. `uiGen` changes on `app:save`,
`app:saveSettings`/`setPref`, any `app.settings:saveSetting`, `notifyTop`,
new covers and `update_status`. If a screen's own state changes while it is
hidden without any of those (a job callback), set `self.kept_gen = nil` (or
call `self:refresh()`, which does that while hidden). A new screen is built
once (by its init), not again by `_show`.

**Files on the device are slow.** The storage is FAT: asking for a file that
does not exist scans the whole folder, and nothing remembers the answer once
the folder changes. Never probe for files per item per repaint or per poll
tick. The cover cache answers from a listing kept in memory
(`Cache:rescan`); use `covers:path/realPath/wants`, not `lfs.attributes`.
`tools/manga-tests/perf_back.lua` counts builds, sorts, file look-ups, forks
and writes for the common back actions: keep them at zero.

**E-ink refresh costs.** `Kit.Screen:refresh()` uses `"ui"` (fast partial).
Screen changes flash only every `App.FLASH_EVERY` (6) navigations; the
transition page and reader menu use `"flashui"`. Do not add full refreshes or
repaint the whole screen for small changes (a badge, a progress line).

**Ids.** Source ids, manga ids and chapter ids are strings. Mihon source ids
are 64-bit: keep them as decimal strings, never `tonumber` them. Suwayomi
entries use the extension's own manga/chapter URLs as ids; the numeric
Suwayomi ids are cached as `suwayomi_id` only.

**Module boundaries.** Non-UI modules must not require UI widgets (see
CONTRACT.md), so tests can load them directly. The app never fetches or
runs remote Lua.

**Which Suwayomi server.** Never read the `suwayomi` setting directly: use
`app:suwayomiConfig()` (or `Suwayomi.config(settings)` outside the app),
which falls back to the KomaHon server, and `app:suwayomiShared()`. The
KomaHon server is one server for every reader, behind a gate: it allows
reading, `fetchExtensions`, installing and updating extensions, and the
library/read-state mutations, and refuses everything that changes it for
the others (repos, settings, uninstall, source preferences, backup uploads,
introspection, logins). On it, hide what would be refused and say why in
one plain line (`Suwayomi.SHARED_NOTE`); `suwayomi.lua` does not send such
requests at all. A refusal arrives as HTTP 403 with
`{"errors":[{"message":…}]}` and is shown as the server wrote it. Never
send a login to the default server. Change servers with
`app:setSuwayomiServer(cfg)`, which drops what the old one listed.

**Sources that are gone.** `app.sources` holds only what the Suwayomi server
runs. A library entry of another source (`app:sourceMissing(entry)`: gone
for good, `app:sourceGone`, or a Suwayomi source not installed) must stay
usable: it keeps read state and downloads, opens downloaded chapters, says
"Source not available"/"not installed" with the source's name (never a raw
id: `app:sourceName(id, plain, entry)`) and offers **Get source**
(`app:sourceFix`/`getSource`; a removed built-in source moves to the
extension that replaced it, `app:convertGone`) or Migrate. Do not drop such
entries otherwise, and keep `removedsources.lua` in step with what backups
need.

**Offline-first.** Turn on Wi-Fi only when the user asked for something that
needs it (`app:needNetwork(fn, opts)`; `app:online` is the same function).
Offline it does not ask and does not block: it toasts "Wi-Fi is off.
Connecting…", returns, connects in the background (60 s limit, then "Could not
connect to Wi-Fi" and all state is dropped) and runs `fn` after "Wi-Fi
connected". Pass `opts.queue = true` for queue work (runs even if the screen
is gone); other work is dropped when its screen closed meanwhile. `opts.declined`
runs when `fn` will not run (failure, timeout, screen closed); use it to undo a
"loading" state. Never show a modal message while connecting. Background
checks (extension updates, auto sync, auto update, covers, tracker updates,
preloads) check `app:isOnline()` and stay silent; reading a downloaded chapter
needs no network. "Online" (`app:isOnline()`) means Wi-Fi
is on and has an address; KOReader's `NetworkMgr:isOnline()` looks a host
name up and can fail on a working connection, so it is not used.

## Secrets and user data

- Never print, log or put in screenshots: the SyncYomi API key, tracker
  tokens and client secrets, the Suwayomi password, or the contents of a
  settings export. `configimport.lua` shows them masked; keep it that way.
- Never write to a user's real SyncYomi data from tests. `sync_live.lua`
  overwrites the data for the API key it gets: use a throwaway server or key.
- `suwayomi_live.lua` installs extensions on the server it is pointed at.
  Use a test server; never point it at the KomaHon server.
- Never commit real backups (`.tachibk`), settings files or credentials.
  `MANGA_REAL_TACHIBK=/path/file.tachibk` lets `tools/manga-tests/backup.lua`
  test a real backup without committing it.
- The KomaHon servers in `buildconfig.lua` are public and named in git on
  purpose. Anybody else's servers (your own Suwayomi or SyncYomi server, a
  test server) stay out of the repository: refer to them generically in docs
  and commit messages ("your SyncYomi server"), and use `example.org` names
  in tests and screenshots.

## Mihon round trips

Backup and sync compatibility was checked against Komikku running in
Waydroid: export or sync from the plugin, restore or sync in Komikku, and
compare. `tools/manga-tests/backup_check.py` is the offline equivalent: a
pure-Python decoder with Mihon's field numbers.

## Long-running scripts

Anything that loops over many items (live runs, packaging,
device installs) must print progress with flush (`[12/400] ...`), checkpoint
partial results to disk so a crash keeps what was done, and have a time
limit. `run.py`, `package_manga.py` and the live tests already do this;
keep it that way when adding new ones.
