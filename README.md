# KomaHon

A Mihon-style manga app for e-readers. KomaHon is a fork of
[KOReader](https://github.com/koreader/koreader) with a manga plugin built in:
browse sources, keep a library with categories, read online or download
chapters, and stay in sync with Mihon through SyncYomi or backup files.
Mihon extensions work through a self-hosted Suwayomi server.

Built on and tested with a Kobo Glo (N613, e-ink). It should run anywhere
KOReader runs, but nothing else has been tried yet.

| Library | Manga | Reader menu |
|---|---|---|
| ![Library](plugins/mangalibrary.koplugin/docs/screenshots/01-library.png) | ![Manga](plugins/mangalibrary.koplugin/docs/screenshots/02-manga.png) | ![Reader menu](plugins/mangalibrary.koplugin/docs/screenshots/06-reader-menu.png) |

## Where things are

- **The app**: [`plugins/mangalibrary.koplugin/`](plugins/mangalibrary.koplugin/).
  Its [README](plugins/mangalibrary.koplugin/README.md) covers installing,
  features and what is not done yet.
- **Notes for coding agents**: [AGENTS.md](plugins/mangalibrary.koplugin/AGENTS.md).
- **Using the same extension server from another app**:
  [EXTENSION-API.md](plugins/mangalibrary.koplugin/docs/EXTENSION-API.md).
- **Tests and screenshot scenarios**: [`tools/manga-tests/`](tools/manga-tests/).
- **Server setup** (Suwayomi units, JPEG proxy, extension updater, the *Send logs*
  endpoint): the separate komahon-backend repository.

## Branches

- `feat/manga-tachiyomi-ui`: KomaHon.
- `master`: upstream KOReader at the point the work started. Pull upstream
  changes into it and merge them over.

Changes to KOReader itself are kept small (the input loop survives a dead
USB-event helper; the power-off message sits at the bottom of the screen).
Everything else is in the plugin.

## Licence

KOReader is AGPL-3.0, and so is this fork. KOReader's own README is in
[README.KOReader.md](README.KOReader.md). Some sources are Lua ports of
Keiyoushi extensions (Apache-2.0); see the plugin README for provenance.

Named after Koma-chan.
