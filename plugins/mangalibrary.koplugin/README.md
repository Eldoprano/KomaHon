# Manga Library for KOReader

An experimental standalone manga library for the Kobo Glo **N613**. Search sources,
select chapters, and download CBZ files over the Kobo's Wi-Fi. Downloaded chapters
remain readable offline. No laptop, Android runtime or companion server is required
after installation. WeebCentral browsing, five chapter downloads and volume
assembly have worked on the Kobo Glo. This newer queue and reader build still
needs an on-device run after installation.

## Install the plugin on existing KOReader

Copy this entire `mangalibrary.koplugin` directory into
`.adds/koreader/plugins/` on the Kobo, then restart KOReader. If KOReader lives in a
different folder, use that installation's `plugins` directory. Enable **Manga
Library** in KOReader's plugin management if necessary. Open **Manga Library**
from the main menu. For a first KOReader installation, use the separate
`INSTALL-KOBO.md` and prepared Kobo bundle.

## Use it

1. Select **Manga Library** in the Kobo's NickelMenu to open a dedicated cover
   grid. The bottom bar shows Library, Browse, Downloads and Categories. Browse
   **MangaDex (English)** or **WeebCentral**, then type a title. A blank query
   lists popular manga. The Glo uses three columns of portrait covers.
2. Select a manga and **Save to library**. **Chapters** lists the oldest first,
   marking read, downloaded and queued chapters. Select one to queue it, or queue
   it and the next four eligible chapters. The manga menu also queues the first
   five eligible chapters.
3. The **Downloads** tab lists each chapter or volume with its manga title,
   progress and retry/cancel actions. A temporary connection, timeout, truncated
   response or HTTP 408/429/5xx is retried up to four times with a short backoff.
   If all attempts fail, tap the failed row to see the saved reason and choose
   **Retry download**. **Clear** removes completed and cancelled entries from
   this screen without deleting manga files or hiding failed jobs.
   Downloads continue while you browse in Manga Library.
   Returning to Kobo pauses them; reopening Manga Library resumes them. Verified
   completed pages are kept after interruption.
4. Choose **Queue next volume…** from a manga and select 5, 10, 20 or a custom
   size from 2–20 chapters. Missing chapters download first; the queue then
   combines them into one stable CBZ. You can queue another volume immediately;
   it reserves the next ungrouped chapters. Existing downloaded chapters can
   also be included. After a volume is built, chapter CBZs are removed only if
   Kobo has not imported them; indexed chapters retain their original files.
   Choose **Import manga** from Kobo's menu after assembly to add the new volume
   to **My Books**. Published volumes never change when later chapters arrive,
   preserving reading progress. New downloads use one readable folder per manga.
   On the N613 install, downloads go to `/mnt/sd/Manga` by default; the folder
   can be changed in plugin settings.
   A confirmation shows the first and last chapter before queueing. If chapter
   numbers inside the selection have gaps, it warns that those chapters may be
   absent from the source or already read/grouped. WeebCentral labels such as
   **Egg 234** are sorted by their number, so a new volume starts with the
   earliest eligible chapter rather than whichever end of the site's list was
   returned first.
5. To read inside KOReader, open **Chapters**, select a saved chapter and choose
   **Read in KOReader**. Pages fit the full screen without cropping; tap left or
   right to turn pages, the centre for the toolbar, or double-tap to toggle zoom.
   A chapter inside a volume opens at that chapter's first page.
6. Create categories in the Categories tab and assign a manga from its menu.
   These organize Manga Library; they do not change Kobo's own Collections.
7. Optional: follow [ANILIST.md](ANILIST.md), copy your token by USB or type it
   on the Kobo, check your account,
   and link the correct edition of each manga. **View / send AniList chapter
   progress** reads the existing count and lets you explicitly send a higher
   whole-number chapter count. Downloads do not count as reading.

The queue downloads one chapter at a time. The Glo has limited memory and
storage; the plugin streams images and ZIP data rather than holding a chapter in RAM.
Volume building streams pages in a subprocess and has a 30-minute cap, 2 GiB
and 2,000-page limits. It may temporarily need space for all selected chapter
files and the combined volume. Choose fewer chapters if a volume exceeds those
limits.
Limits are 32 MiB per image, 512 MiB and 1,000 pages per chapter, a 60-second
deadline per HTTP request, and a 30-minute chapter budget checked between
requests and during archive creation. DNS resolution may exceed the request
deadline; network operations remain cancellable from the screen. Packaging
temporarily requires space for both the saved pages and the completed CBZ.

## What “extension support” means here

This is **not an APK loader or a universal Kotlin-to-Lua converter**. Mihon APKs
cannot run directly inside KOReader's Lua runtime. Instead, the plugin runs
native source adapters:

| Source | Implementation | Validation |
| --- | --- | --- |
| WeebCentral | Lua port of current Keiyoushi source endpoints and selectors | Parser fixtures pass. Search, page discovery and download worked on the connected Kobo; this development connection receives Cloudflare's block page. |
| MangaDex, English | Official public API, hosted chapters and Data Saver images | Live search, chapter lists and page discovery tested. Availability varies by title. |

The supplied `tachiyomi-en.weebcentral-v1.6.25.apk` URL was reachable. The APK
was not modified, installed or executed. The native adapter follows the current
published source, not a claim of exact binary compatibility with that APK.

Other sources can be installed by placing a **reviewed native Lua adapter** in
`sources/` and restarting KOReader. A source must be ported individually; APK
files copied there will not work. There is no extension marketplace/updater in
this version. Sources requiring JavaScript, browser login or anti-bot challenges
may need a companion service. [Suwayomi](https://github.com/Suwayomi/Suwayomi-Server)
is an existing Mihon-compatible server option, but this package does not include
a Suwayomi connector.

### Adapter contract

Return a table with `id`, `name` and these colon methods:

```lua
source:search(http, query, page)
-- { items = { { id = "stable-id", title = "Title", url = "https://…" } }, has_next = false }
source:chapters(http, manga)
-- { { id = "chapter-id", title = "Chapter 1", url = "https://…", number = 1 } }
source:pages(http, chapter)
-- { { url = "https://…/page.jpg", headers = { Referer = "https://…" } } }
```

Use `http:get(url, headers)` or `http:json(url)` for bounded verified HTTPS.
Return all chapters, preserving source chapter IDs; do not infer ambiguous
chapter numbers. Images must be JPEG, PNG, GIF or WebP. AVIF is rejected.
No remote source code is fetched or executed by the plugin. Installed Lua
adapters have the same device access as other KOReader plugins.

## Troubleshooting and limitations

- **HTTP 403 / Cloudflare:** the source blocks this connection. The plugin does
  not bypass browser challenges. Try another supported source. WeebCentral is
  experimental until verified from the reader's Wi-Fi network.
- **HTTP 404 after a chapter is listed:** a source may list a removed/unavailable
  chapter. Other titles/chapters can still work; this happened in live tests.
- **HTTPS failure:** check Wi-Fi and the Kobo's date. TLS certificate checks
  remain enabled; `cacert.pem` is the bundled Mozilla CA store from curl.se.
- **HTTP proxy configured:** disable it for this plugin. This transport requires
  direct HTTPS so certificate and hostname validation cannot be bypassed by
  LuaSocket's proxy handling.
- **Interrupted download:** temporary failures retry automatically. If a job
  still fails, tap it in Downloads and choose Retry. Hidden `.pages` folders
  beside the CBZ hold partials. Completed chapters remove their own partials.
  Do not remove those folders if you want to resume.
- **Missing chapter numbers:** the volume preview flags gaps but cannot fetch
  chapters that WeebCentral does not list. Cancel the preview if its start or
  range is wrong, and inspect the Chapters list before queueing again.
- **Storage full:** free space in your chosen manga folder, then retry. Already
  downloaded books are never deleted by the plugin to make room.
- **Reading progress:** AniList syncing is manual and requires user-confirmed
  counts. Scores, complete library mirroring, automatic end-of-chapter updates,
  subscription polling are not implemented. Volume queues select up to 20
  eligible chapters; they do not infer reading progress for unimported books.
- **Kobo reading status:** after Nickel imports a CBZ, Manga Library reads
  Nickel's book status without modifying its database. You can also mark a
  chapter read/unread in the plugin. Categories and queue state live in the
  plugin's own settings.
- **KOReader settings and SSH:** From Library, tap **Menu** at the top right,
  then **KOReader settings** to open KOReader's own settings. The same menu has
  **SSH server: Off/On** for a manual toggle. This requires KOReader's SSH
  plugin to be enabled, key-only login configured, and your public key in
  `.adds/koreader/settings/SSH/authorized_keys`; see the official
  [KOReader SSH guide](https://github.com/koreader/koreader/wiki/SSH). The
  server runs while KOReader is open, not while using Nickel alone. The menu
  does not enable SSH at startup.

## Licence and provenance

Plugin integration follows this repository's AGPL-3.0 licence (see `COPYING`).
WeebCentral's adapted source attribution and Apache-2.0 licence are in
`sources/NOTICE.md` and `sources/LICENSE-WeebCentral.txt`. The CA data is from
[Mozilla via curl](https://curl.se/docs/caextract.html), under MPL-2.0; see
`LICENSE-MPL-2.0.txt`. No manga artwork or APK binaries are distributed here.

The official unmodified KOReader and NickelMenu release binaries included in
the installation bundle retain their own licences and notices. Their source is
available at https://github.com/koreader/koreader/tree/v2026.07.1 and
https://github.com/pgaskin/NickelMenu/tree/v0.6.0.
