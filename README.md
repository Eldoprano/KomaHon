<p align="center">
  <img src="plugins/mangalibrary.koplugin/docs/logo.png" alt="KomaHon logo" width="200">
</p>

# KomaHon

A Mihon-style manga app for e-readers. KomaHon is a fork of
[KOReader](https://github.com/koreader/koreader) with a manga plugin built in:
browse sources, keep a library with categories, read online or download
chapters, and stay in sync with Mihon through SyncYomi or backup files.
Its sources are Mihon extensions, running on the KomaHon server or on your
own Suwayomi server.

Built on and tested with a Kobo Glo (N613, e-ink). It should run anywhere
KOReader runs, but nothing else has been tried yet.

| | | | |
|---|---|---|---|
| ![Library](plugins/mangalibrary.koplugin/docs/screenshots/01-library.png) | ![Manga page](plugins/mangalibrary.koplugin/docs/screenshots/02-manga.png) | ![Updates](plugins/mangalibrary.koplugin/docs/screenshots/03-updates.png) | ![Extensions](plugins/mangalibrary.koplugin/docs/screenshots/04-browse-ext.png) |
| Library | Manga page | Updates | Browse → Extensions |
| ![Download queue](plugins/mangalibrary.koplugin/docs/screenshots/05-downloads.png) | ![Reader menu](plugins/mangalibrary.koplugin/docs/screenshots/06-reader-menu.png) | ![Chapter transition](plugins/mangalibrary.koplugin/docs/screenshots/07-reader-transition.png) | ![Settings](plugins/mangalibrary.koplugin/docs/screenshots/08-settings.png) |
| Download queue | Reader menu | Chapter transition | Settings |

## What it can do

- **Sources are Mihon extensions.** They run on a
  [Suwayomi-Server](https://github.com/Suwayomi/Suwayomi-Server), which runs
  the same extensions Mihon uses; KomaHon shows their sources to browse,
  search, read and download. Out of the box that is the KomaHon server, so
  there is nothing to set up: install the extensions you want in **Browse →
  Extensions**. The server keeps them up to date. A manga synced from your
  phone whose extension the server doesn't have yet gets it installed the
  first time you open it, and after restoring a backup KomaHon offers to
  install the extensions it needs.
- **Or your own Suwayomi server**, set in **Settings → Suwayomi server**.
  There you also choose the extension repositories (Keiyoushi, for example)
  and can remove extensions; the KomaHon server is shared by everyone, so it
  picks its repositories itself. One command starts such a server on a
  computer at home: see [Your own server](#your-own-server).
- **Browse** sources by language with Popular, Latest, Search and filters,
  search all of them at once, and **migrate** a manga to another source
  keeping read chapters, categories and trackers.
- **Read online or download.** An online chapter opens as soon as its first
  pages are in, and the rest arrive while you read. Downloads have a queue
  you can pause, reorder and cancel, survive a restart, can run ahead while
  you read, and go to the device or an SD card. Only the last 3 chapters you
  read stay downloaded (Settings → Download options → Keep read chapters).
- **A reader made for manga**: left to right, right to left, vertical and
  webtoon, set per manga; double-tap zoom; a page fitted to the width moves
  up and down with your finger; a compact Mihon-style menu; and a page
  between chapters that takes you to the next one.
- **Trackers**: AniList, MyAnimeList, Kitsu, MangaUpdates, Shikimori and
  Bangumi. Log in by scanning a QR code with your phone; progress is updated
  after reading. Setup: [TRACKING.md](plugins/mangalibrary.koplugin/TRACKING.md).
- **Bring your Mihon library over.** Make a backup in Mihon (or TachiyomiSY,
  Komikku), then in KomaHon go to **More → Data and storage → Restore
  backup** and choose **Upload from your phone**: scan the QR code and pick
  the backup file. Library, categories, read chapters and trackers come
  along. Copying the `.tachibk` over USB works too.
- **SyncYomi sync** keeps KomaHon and Mihon in step: when KomaHon opens,
  after reading, and when Wi-Fi connects. Details:
  [SYNC.md](plugins/mangalibrary.koplugin/SYNC.md).
- **Settings import**: your server, SyncYomi key, tracker logins and a
  Mihon backup from one settings file or a link, with a preview of what
  will change. Secrets are never shown on screen. A file named
  `mangalibrary-config.json` in the top folder of the Kobo is offered when
  KomaHon opens.
- **Offline first**: Wi-Fi is used only when something needs it, downloaded
  chapters open without a network, and the download queue waits for Wi-Fi.
- **Library, Updates and History** as in Mihon, with categories, filters,
  unread and download badges, and a button on each cover that opens the next
  chapter.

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
   before doing anything the README doesn't say. When it's done, tell me
   how to open KomaHon and how to bring my Mihon library over.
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

1. Connect the Kobo to Wi-Fi first, in the Kobo's own settings. Turning
   Wi-Fi on from inside KOReader doesn't always work.
2. On the Kobo's home screen, tap **KomaHon** in the bottom bar (the book
   icon), then **KomaHon** in the small menu that opens. The library opens;
   the first start takes a few seconds.
3. Go to **Browse** and pick a source. More are in the **Extensions** tab:
   tap **Install** next to one. Search for a title, add it to the library,
   and tap a chapter to read it.
4. Coming from Mihon? **More → Data and storage → Restore backup → Upload
   from your phone** brings your library over (see above).

To leave, use **More → KOReader file browser**, then KOReader's menu
(**☰ → Exit**) to get back to the Kobo's home screen.

**Other KOReader devices** (Kindle, PocketBook, Android): unzip
`KomaHon-…-plugin.zip` from the release into KOReader's `plugins/` folder
and restart KOReader. Open it from KOReader's top menu (search tab → **KomaHon**). Only
the Kobo Glo has been tested.

## Your own server

KomaHon works out of the box with the KomaHon server, which everybody
shares. If it is slow, blocked or gone, run your own on any computer that
stays on (a home server, a Raspberry Pi, an old laptop, a VPS) with Docker:

```sh
git clone https://github.com/Eldoprano/komahon-backend
cd komahon-backend/selfhost
./setup.sh
```

It starts Suwayomi with the Keiyoushi extensions, prints the address and
login for the Kobo, and writes `mangalibrary-config.json` with both.
[komahon-backend](https://github.com/Eldoprano/komahon-backend#a-server-for-yourself)
has the details and three prompts for a coding agent: set up the server,
update it, and set up the Kobo. A plain Suwayomi-Server works as well; see
[SUWAYOMI.md](plugins/mangalibrary.koplugin/SUWAYOMI.md).

### One settings file for the Kobo

Copy `mangalibrary-config.json` to the top folder of the Kobo and open
KomaHon with Wi-Fi on. It shows what the file sets, asks before applying,
then loads the server's sources. The file can hold:

- `suwayomi`: your server's address and login (what `setup.sh` writes);
- `backup`: the name of a Mihon backup lying next to the file. It is
  restored with the same questions as **Restore backup**, including the
  offer to install the extensions it uses;
- `syncyomi` and `trackers`: your SyncYomi server and key, tracker tokens.

[`tools/config-template.json`](tools/config-template.json) is an example
with every block explained. Each file is offered once (again after you
change it); **More → Data and storage → Import from a file on
this device** imports it at any time. Delete the file from the Kobo
afterwards: it holds your passwords.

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

- One tap from the Kobo's home screen. NickelMenu always opens its menu
  first, so it takes two.
- Starting straight into KomaHon when the Kobo turns on.
- Reading online: reaching pages that were still downloading when the
  chapter opened reloads the chapter for a moment.
- Untested on devices other than the Kobo Glo.

## More documentation

- [SYNC.md](plugins/mangalibrary.koplugin/SYNC.md): Mihon backups and SyncYomi.
- [SUWAYOMI.md](plugins/mangalibrary.koplugin/SUWAYOMI.md): the KomaHon server, and running your own
  Suwayomi-Server.
- [EXTENSION-API.md](plugins/mangalibrary.koplugin/docs/EXTENSION-API.md): using the same server setup
  from other apps.
- [TRACKING.md](plugins/mangalibrary.koplugin/TRACKING.md): tracker setup.
- [CONTRACT.md](plugins/mangalibrary.koplugin/CONTRACT.md): source and library data contracts.
- [AGENTS.md](plugins/mangalibrary.koplugin/AGENTS.md): notes for people and coding agents working on
  the code (layout, tests, packaging, gotchas).

## Where things are

- **The app**: [`plugins/mangalibrary.koplugin/`](plugins/mangalibrary.koplugin/). Everything KomaHon does lives in this folder.
- **Tests and screenshot scenarios**: [`tools/manga-tests/`](tools/manga-tests/).
- **Server side**: [komahon-backend](https://github.com/Eldoprano/komahon-backend)
  has everything to host your own: Suwayomi-Server with the extension
  updater, phone login for trackers, backup upload from the phone, and the
  log upload used in bug reports.

## Branches

- `feat/manga-tachiyomi-ui`: KomaHon.
- `master`: upstream KOReader at the point the work started. Pull upstream
  changes into it and merge them over.

Changes to KOReader itself are kept small (the input loop survives a dead
USB-event helper; the power-off message sits at the bottom of the screen).
Everything else is in the plugin.

## Licence and provenance

AGPL-3.0 (see [COPYING](COPYING)), like KOReader. Icons: Material Design Icons
(Apache-2.0, `plugins/mangalibrary.koplugin/icons/LICENSE.txt`). CA bundle: Mozilla via curl (MPL-2.0).
No APK binaries are distributed; the only manga artwork is the cover thumbnails and one page in the screenshots.

KOReader's own README is in [README.KOReader.md](README.KOReader.md).

Named after Koma-chan ❤️
