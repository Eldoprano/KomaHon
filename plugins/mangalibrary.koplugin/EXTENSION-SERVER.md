# Hosting your own extension server

An extension server is a folder of static files: an `index.json` that lists
the extensions, plus the Lua files it names. Any web host that serves plain
files can host one, for example GitHub Pages, a VPS with nginx, a NAS, or
`python3 -m http.server` on your PC. The app downloads the files, checks each
one against its SHA-256 digest, and installs it.

While Browse is open the app checks the servers for new versions, at most once
every 12 hours and only when Wi-Fi is already on. It never turns Wi-Fi on for
this. When an installed extension has a newer version on a server:

- the extension shows an **Update** button,
- **Update all** appears in the list and in the ⋮ menu,
- the Browse tab in the bottom bar shows how many updates are waiting.

A newer server copy of a bundled source (one shipped with the plugin, like
MangaDex or Asura Scans) replaces the bundled copy. If the downloaded file ever
fails to load, the app falls back to the bundled copy. To go back to the
bundled copy yourself, tap the extension, then **Remove downloaded copy**.

## What is on the server

`tools/build_extension_repo.py` builds the folder from this repository:

```
index.json            the list of extensions the app reads
repo.json             server name and format (informational)
index.html            a small human-readable listing
catalog/<id>.lua      catalog sources      (plugins/mangalibrary.koplugin/catalog/)
sources/<id>.lua      bundled sources      (MangaDex, WeebCentral)
sources/lib/<x>.lua   shared libraries     (plugins/mangalibrary.koplugin/sources/lib/)
```

Each entry in `index.json` looks like this:

```json
{ "id": "asurascans", "name": "Asura Scans", "lang": "en", "version": 1, "nsfw": false,
  "file": "catalog/asurascans.lua", "path": "catalog/asurascans.lua", "sha256": "…",
  "deps": [ { "path": "sources/lib/html.lua", "sha256": "…" } ] }
```

On the device, files are saved in the same layout under
`<koreader settings>/mangalibrary-extensions/`. That way a catalog source still
finds its libraries through `../sources/lib/`. A library missing from the
server is copied from the plugin's bundled `sources/lib/`.

`file` may be relative to `index.json` (as the build writes it), start with
`/`, or be a full `https://` URL. Entries without `path` and `deps` are
installed as old-style single-file adapters.

**Versions.** The app offers an update only when `version` goes up. Versions
come from the sources themselves, not from the build. The build reads them from
`catalog/index.lua` for catalog sources, and from the source file or its
library's `VERSION` constant for bundled sources (MangaDex uses
`mangadex_base.lua`'s `Base.VERSION`). After you change a source:

1. Bump its `version` (or the family library's `VERSION`, which bumps every
   source of that family).
2. Regenerate the index:
   `./luajit -lsetupkoenv tools/manga-tests/gen_catalog_index.lua <repo>` (from
   the KOReader runtime directory). `tools/manga-tests/run.py` checks that it
   is up to date.

The build is deterministic. The same checkout always produces identical files,
and files left over from an earlier build are deleted (a `CNAME` file is kept).

## Option A: GitHub Pages (automatic)

1. Push this repository (or your fork) to GitHub.
2. In the repository, open **Settings → Pages → Build and deployment** and set
   **Source** to **GitHub Actions**.
3. The workflow `.github/workflows/extension-repo.yml` runs on every push to
   `master` or `main` that touches the catalog, the sources or the build
   script. You can also start it by hand from the **Actions** tab ("Run
   workflow"). It builds the folder, checks that a second build gives the same
   result, and deploys it.
4. The server address is `https://<owner>.github.io/<repository>/`, also shown
   in the workflow run's deploy step. Open it in a browser: you should see the
   extension list, and `…/index.json` should load.

GitHub allows only one Pages site per repository. If this repository's Pages
is already used for something else, host the server elsewhere (option B) or in
a separate repository.

## Option B: any static web server

```sh
python3 tools/build_extension_repo.py /var/www/manga-extensions --name "My extensions"
```

- Serve that folder, for example with nginx
  `location /manga-extensions/ { root /var/www; }`, or for a quick test:
  `cd /var/www/manga-extensions && python3 -m http.server 8080`.
- Run the same command again whenever you want to publish changes.
- Plain `http://` works too, for example a server on your LAN. HTTPS is still
  better: the digests come from `index.json`, so whoever can change the index
  can change the code.
- Only add servers you trust. Extensions are Lua code that runs inside
  KOReader.

## Point the app at the server

Go to **Browse → Extensions → ⋮ → Extension repos**, or tap the **Extension
repos** row at the top of the Extensions tab. The page has two lists: the
Mihon extension repos of your Suwayomi server (Mihon extensions run there;
**Add Mihon repo** adds one to the server) and the KomaHon extension servers
described here. It also has the **Show 18+ sources** switch.

- **Add KomaHon server.** Enter the server address, such as
  `https://you.github.io/koreader/` or `http://192.168.1.10:8080/`.
  `index.json` is added automatically. You can also enter a full URL to an
  index file.
- **Tap a server** to:
  - **Use only this server** (switch servers),
  - **Disable** or **Enable** it,
  - **Edit address**,
  - **Remove** it. Extensions you installed from it stay installed.
- **Check for updates now** checks right away. It may ask to turn on Wi-Fi,
  because you asked for it.

The Extensions tab then lists the server's extensions. **Install** downloads
an extension. **Update** and **Update all** install newer versions.

When several servers list the same extension, the highest version wins. If the
versions are equal, the server higher in the list wins.

## Testing

`tools/manga-tests/extension_repo.lua` (part of `tools/manga-tests/run.py`)
builds a server into a temporary folder and serves it through a fake HTTP
client. It covers:

- index parsing,
- rejection of a wrong digest,
- update detection and the 12-hour, online-only check,
- library loading for downloaded catalog sources,
- preference over the bundled copy, and falling back to it,
- Update all, uninstalling, and switching servers.
