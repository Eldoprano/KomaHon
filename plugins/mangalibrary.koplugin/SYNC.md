# Mihon backups and SyncYomi sync

Two features, one data format:

* **Backup import/export** reads and writes Mihon / Tachiyomi / TachiyomiSY
  backups (`.tachibk` = gzip of the protobuf `Backup` message).
* **Sync** talks to a [SyncYomi](https://github.com/SyncYomi/SyncYomi) server,
  the self-hosted sync server that TachiyomiSY, Komikku and Suwayomi use. Your
  Kobo then shares reading progress with your phone.

Modules: `protobuf.lua` (wire format), `gzip.lua` (zlib through ffi),
`backup.lua` (Mihon format and library mapping), `sync.lua` (SyncYomi client
and merge). None of them load UI widgets.

## Importing a Mihon backup

1. In Mihon: *More → Settings → Data and storage → Create backup*. You get a
   file like `app.mihon_2026-11-28_21-05.tachibk` (TachiyomiSY/Komikku backups
   work too).
2. Connect the Kobo over USB and copy the file to a folder named `Mihon` at the
   top of the drive. On the device that folder is `/mnt/onboard/Mihon/`. Any
   folder works if the UI lets you pick the file; `Mihon/` is the default
   place the importer should look.
3. Run *Import Mihon backup* in Manga Library.

No cable? In *Restore backup*, tap *Upload from your phone* (builds with a
komahon-backend server, see `buildconfig.lua`): the Kobo shows a QR code, the
phone page encrypts the backup in the browser (AES-256-GCM, the key stays in
the QR code) and uploads it, and the Kobo downloads, decrypts and restores it.
The server keeps only the encrypted file, deletes it once the Kobo has it, and
after 15 minutes in any case. It is saved as
`<download folder>/backups/from_phone_<date>.tachibk`. Code:
`phonebackup.lua`, `ui/backup_phone.lua`; tests: `tools/manga-tests/phonebackup.lua`,
`backup_phone_ui.lua`, and `backup_e2e.py` against a local server.

What gets imported, per manga: title, author, artist, description, genres,
status, cover URL, whether it is in the library, date added, categories,
chapters (name, number, scanlator, upload date), read/bookmark state, last page
read, reading history, reader mode (left-to-right, right-to-left, vertical,
webtoon) and trackers (MyAnimeList, AniList, Kitsu, MangaUpdates, Shikimori,
Bangumi, …). Existing entries are merged: a chapter counts as read if either
side has it read, and the higher page wins.

Which source a manga opens with:

| Mihon source | Here | Ids |
|---|---|---|
| any Mihon extension | `suwayomi:<mihon source id>`: the same extension on the Suwayomi server (the KomaHon server, or your own) | the Mihon URL is the id |
| a manga this library already holds under a source KomaHon no longer has (`mangadex`, `weebcentral`, `mangakakalot`, …) | that entry | per source, in `removedsources.lua`; Mihon's url and memo are kept for the way back |
| any source, in a build without a Suwayomi server | kept as `mihon:<mihon source id>` by a restore, listed as *unknown source* by a sync | the Mihon URL is the id |

Older versions of KomaHon had MangaDex, WeebCentral and 34 other sources
built in. Manga added with them stay in the library, with what you read and
downloaded, and say **Source not available**. Where the server has the
Mihon extension that replaced the source, **Get source** on the manga page
installs it and moves the manga there with what you read and downloaded;
otherwise **Migrate** moves one to a matching Mihon extension (More →
*Migrate N manga from removed sources* goes through all of them). Until then a backup or a sync still carries them
as the Mihon manga they are, so the phone keeps seeing them and their
progress, and they come back to the same entry here.

Unknown sources are reported with their name and number of manga
(`result.unknown_sources`), and their entries are returned raw
(`result.unresolved_manga`), so an export or a sync can carry them along
unchanged.

The original Mihon values are kept in each entry (`entry.mihon.source_id`,
`entry.mihon.url`, `chapter.mihon_url`, plus Mihon-only fields such as notes,
chapter flags and fork extras). This lets an entry be linked to another source
later, and an export gives Mihon back what it wrote.

## Exporting for Mihon

*Export Mihon backup* writes `Mihon/app.mihon_<date>.tachibk`. In Mihon:
*Settings → Data and storage → Restore backup*. Mihon merges the same way it
merges its own backups. Entries from sources Mihon does not know (for example a
source only this plugin has) are left out and listed in the result.

## Sync with SyncYomi

### Server

```sh
mkdir -p syncyomi/config
printf 'host = "0.0.0.0"\nport = 8282\n' > syncyomi/config/config.toml
docker run -d --name syncyomi --restart unless-stopped \
  -p 8282:8282 -v "$PWD/syncyomi/config:/config" ghcr.io/syncyomi/syncyomi:latest
```

Open `http://<server>:8282`, create the admin user, then *Settings → API keys →
Create*. Use **the same API key on every device** that should share a library.

### Clients

* Phone (TachiyomiSY / Komikku): *Settings → Data and storage → Sync → SyncYomi*,
  host `http://<server>:8282` (or your https URL), the API key.
* Kobo: Manga Library *Settings → Sync*, same host and key. For a plain
  `http://` LAN address turn on *Allow HTTP*. Over the internet, put the server
  behind HTTPS (reverse proxy); the plugin checks certificates.

Mihon itself has no sync service, so a stock-Mihon phone can only exchange data
through backup files. TachiyomiSY, Komikku and Suwayomi-Server sync directly.

### What happens during a sync

The plugin implements both SyncYomi protocols and picks one automatically:

* **v2** (servers ≥ 1.6, probed with `GET /api/sync/v2/capabilities`): the
  device posts what changed since its last upload to `/api/sync/v2/merge`
  (the whole library on the first sync, once a day, or when the server asks),
  and the server sends back what the device is missing. Deleted categories go in
  `X-Sync-Deleted-Categories`; manga deleted elsewhere arrive as tombstones.
* **v1** (older servers): download `/api/sync/content` (`If-None-Match`),
  merge locally with TachiyomiSY's rules, upload with `If-Match`. If another
  device uploaded in between (HTTP 412), the plugin downloads and merges once
  more.

Merge rules (TachiyomiSY `SyncService`/`SyncManager`, and the SyncYomi server):
every manga, chapter and category has a `version` that goes up when you change
it. When both sides have an item, the higher version wins and its state replaces
the other. So *marking a chapter unread* or *removing a manga from the library*
also syncs. It is not an OR merge like a backup restore. An item only one side
has is kept if it changed after the last sync, otherwise it counts as deleted.
Reading history keeps the latest read time. Tracker progress only moves forward.

What a device uploads: its library, manga outside the library with a read
chapter, every manga it uploaded before, and every manga it holds that the
server holds too. The last rule matters after restoring a phone's backup: the
phone also syncs manga that were only opened, and they come back from the
backup with no read chapter. When two entries here are the same manga to
Mihon (a copy under a removed source next to the extension's), one is
uploaded, the one in the library first.

Automatic syncs are throttled: after reading, one sync runs once no chapter
has been closed for four minutes (reading several in a row syncs once), and
open, wake and Wi-Fi syncs wait at least ten minutes between runs. They never
ask for Wi-Fi. A v1 sync whose server data is unchanged (`304`) and where
nothing changed here (no version bump, no manga added or removed) sends no
upload at all; the v1 protocol otherwise always carries the whole library.

A v1 upload that would leave the server with clearly fewer manga than it has
(more than three and more than 5 %) stops with "Sync stopped: the upload would
remove N of M manga from the server" and uploads nothing. Removing that many
manga from this device at once is the only thing that should trigger it.

Versions are bumped at the start of each sync for whatever changed since the
previous one (favorite, description, categories, read/bookmark/page state). The
bookkeeping lives in `entry.mihon` and in the sync state table.

### Integration (for the UI code)

```lua
local Backup = dofile(HERE .. "backup.lua")
local Sync = dofile(HERE .. "sync.lua")

-- import
local library, categories, report = Backup.importFile(path, app.library, app.categories,
    { suwayomi_fallback = has_suwayomi })
-- report.stats = { manga, chapters, read, skipped, added, updated, ... }
-- report.unknown_sources = { { id = "…", name = "Toonily", count = 17 }, ... }
-- report.category_meta: keep it (e.g. settings "mihon_categories") for a faithful export

-- export
local backup, skipped = Backup.fromLibrary(app.library, app.categories,
    { category_meta = settings.mihon_categories })
Backup.write("/mnt/onboard/Mihon/" .. Backup.filename(), backup)

-- sync: many requests, so run it as one background job with http_direct and
-- copy the results back (the job runs in a forked process)
local state = settings:readSetting("sync_state") or {}
local sync = Sync.new(app.http_direct, {
    url = cfg.url, api_key = cfg.api_key, allow_http = cfg.allow_http,
    state = state, suwayomi_fallback = has_suwayomi,
    foreign_path = DataStorage:getSettingsDir() .. "/mangalibrary_sync_foreign.tachibk",
})
local lib, cats, stats = sync:syncNow(app.library, app.categories)
-- persist lib, cats and sync.state (settings "library", "categories", "sync_state")
```

`stats` holds `protocol`, `uploaded`, `added`, `updated`, `kept_local`,
`chapters`, `unresolved`, `categories_added`/`categories_removed` and `deleted`
(library keys the server deleted; their downloads stay on disk).

`foreign_path` stores manga from sources this device cannot open, so a v1
upload never drops another device's entries. It is a small `.tachibk`, not
part of the settings file.

## Any Mihon extension through Suwayomi

Every source runs as the real Mihon extension on a
[Suwayomi-Server](https://github.com/Suwayomi/Suwayomi-Server): the KomaHon
server, or your own (Settings → Suwayomi server, or a settings import with a
`suwayomi` block; see [SUWAYOMI.md](SUWAYOMI.md)).

- Synced manga land in the library as `suwayomi:<mihon source id>`, with
  Mihon's own manga/chapter URLs as ids.
- After a restore, the extensions the backup's manga need and the server
  does not run yet are listed, with **Install** and **Not now**.
- Opening one whose extension the server lacks installs exactly that
  extension on the server (same name, source id checked). The server only
  keeps what is actually read.
- A manga your own server has never seen is added through a one-manga backup
  upload, not as a favourite, so the server's own library stays empty. The
  KomaHon server takes no uploads: there the manga is looked up with a
  search for its title in its source.
- When an extension changed its chapter URLs (MangaFire did), read marks,
  bookmarks and pages follow by chapter number, like Mihon's migration.
- Exported/synced back, the ids are the extension's URLs again, so the
  phone sees the progress.

Extensions removed from Keiyoushi need another repository on the server.
On your own server add it in Browse → Extensions → Extension repos; the
KomaHon server picks its repositories itself. Komikku's merged entries have
no extension.

Some sources only serve AVIF (Hitomi), which KOReader cannot decode. With
`"avif_proxy": true` in the `suwayomi` settings, pages and covers go through
`suwayomi/suwayomi-jpeg-proxy` in komahon-backend (Caddy `handle_path /jpeg/*`),
which turns AVIF into JPEG on the fly (~0.1 s a page) and passes everything
else through; the direct URL stays as a fallback.

### Reference deployment (Debian VPS, 2 GB RAM)

Unit files and the updater script are in `suwayomi/` of the komahon-backend
repository.

- `/opt/suwayomi`: release tarball with bundled JRE, Electron removed.
- `suwayomi.service`: user `suwayomi`, data in `/var/lib/suwayomi/data`,
  `-Xmx384m`, `MemoryMax=750M`, listens on 127.0.0.1:4567 only; about
  560 MB resident.
- `server.conf`: `authMode = BASIC_AUTH` (a private server), Keiyoushi in `extensionStores`,
  `kcefEnabled = false`, library updates off (the e-reader does its own).
- Caddy: `suwayomi.<domain>` with `handle_path /jpeg/* { reverse_proxy 127.0.0.1:4568 }`
  and everything else to 127.0.0.1:4567.
- `suwayomi-jpeg-proxy.service` (needs `libavif-bin`): AVIF → JPEG on
  127.0.0.1:4568; the client's login is passed to Suwayomi, which checks it.
- `suwayomi-update-extensions.timer`: every 6 h runs
  `/usr/local/bin/suwayomi-update-extensions`, which refreshes the
  repositories and updates every installed extension with a new version
  (`journalctl -u suwayomi-update-extensions` shows what changed).

## Limitations

* Sync never applies app or extension settings from a backup (preferences,
  extension repos, saved searches); they are kept as raw data. Importing a
  backup through *Data and storage → Import settings* does read the SyncYomi
  server/key and tracker logins from its preferences (see `configimport.lua`).
* Removing a manga from its *last* category does not sync: an incoming copy
  with no categories keeps the local ones (TachiyomiSY behaves the same).
  Moving it between categories and deleting categories do sync.
* v1 is TachiyomiSY's merge with one change: on the very first sync of a device
  that already has a library, the merged result is applied locally instead of
  waiting for the next sync.
* Mihon's per-chapter "memo" and fork-specific fields (SY merged entries,
  custom titles, …) are carried through untouched, not interpreted.
* Long ids (Mihon source ids are 64-bit) are kept as decimal strings
  (`entry.mihon.source_id`); never convert them to numbers.

## Tests

```sh
cd ~/Projects/koreader-refs/runtime/lib/koreader
SDL_VIDEODRIVER=dummy ./luajit -lsetupkoenv <repo>/tools/manga-tests/backup.lua <repo>
SDL_VIDEODRIVER=dummy ./luajit -lsetupkoenv <repo>/tools/manga-tests/sync.lua <repo>
# optional: a real backup (round trip + independent decoder), never commit one
MANGA_REAL_TACHIBK=/path/backup.tachibk ...backup.lua
# live server (overwrites that key's data; use a throwaway key)
SYNCYOMI_URL=http://127.0.0.1:8282 SYNCYOMI_KEY=... ./luajit -lsetupkoenv <repo>/tools/manga-tests/sync_live.lua <repo>
```

`run.py` runs `backup` and `sync`, then `backup_check.py`, an independent
pure-Python protobuf decoder that uses Mihon's field numbers and checks wire
types and the fields Mihon requires.
