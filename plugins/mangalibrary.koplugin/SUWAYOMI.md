# Mihon extensions through Suwayomi-Server

KOReader cannot run Android APKs. [Suwayomi-Server](https://github.com/Suwayomi/Suwayomi-Server)
can: it loads the same Mihon/Keiyoushi extension APKs that the Mihon app uses and
offers them over a GraphQL API. KomaHon connects to such a server (`suwayomi.lua`):
every source the server has installed shows up on the Kobo, and these are all the
sources KomaHon has. The server also fetches the page images and serves them to the
Kobo. Sources that need special headers, cookies or decryption work the same way they
do in Mihon.

## The KomaHon server (the default)

Until you set a server of your own, KomaHon uses the KomaHon server
(`suwayomi_url` in `buildconfig.lua`). There is nothing to enter and no login.

It is one server for everybody who uses KomaHon, so what would change it for the
others is not offered there:

| on the KomaHon server | |
| --- | --- |
| browse, search, read, download | yes |
| install an extension (Browse → Extensions, or when a synced manga needs it) | yes |
| update extensions (Browse → Extensions → refresh; the server also does it by itself every 6 hours) | yes |
| uninstall an extension | no; "Remove" hides it on this device (Browse → Extensions → Hidden sources restores it). On your own server with a login, "Uninstall" removes it for real |
| add or remove extension repositories | no: the KomaHon server picks its extension repositories |
| change a source's settings | no |

A gate in front of the server refuses these requests as well (HTTP 403 with the
reason, which KomaHon shows as it is).

To use your own server, go to **Settings → Suwayomi server → Use your own server** and
enter its address (and login). **Use the KomaHon server** on the same page goes back.
The rest of this page is about running your own.

Tested with Suwayomi-Server **v2.4.2373** (docker tag `stable`, November 2026) and the
Keiyoushi extensions MangaPill 1.6.1 and MangaDex 1.6.5. The bridge also detects the
older v2.0–v2.2 schema (`settings.extensionRepos`, `isNsfw`), but that path has only
been tested offline.

## 1. Run the server (docker)

The short way is `selfhost/setup.sh` in
[komahon-backend](https://github.com/Eldoprano/komahon-backend#a-server-for-yourself):
it starts Suwayomi with PostgreSQL, a gate with a login in front of it and the
AVIF converter, generates the login, presets the Keiyoushi repository and writes a
settings file that connects the Kobo (section 3 is then one file to copy). The rest
of this section is a plain Suwayomi-Server by hand.

A small VPS (1 vCPU, 1–2 GB RAM, about 3 GB disk) is enough. Java takes most of the memory.

`docker-compose.yml`:

```yaml
services:
  suwayomi:
    image: ghcr.io/suwayomi/suwayomi-server:stable
    container_name: suwayomi
    restart: unless-stopped
    environment:
      TZ: Europe/Berlin
      AUTH_MODE: basic_auth          # the Kobo sends HTTP Basic auth
      AUTH_USERNAME: kobo
      AUTH_PASSWORD: change-me-long-random
      WEB_UI_ENABLED: "true"         # browser UI at /, handy for setup; "false" saves a download
      KCEF_ENABLED: "false"          # no embedded Chromium WebView needed for most sources
      # Cloudflare-protected sources (see section 4):
      # FLARESOLVERR_ENABLED: "true"
      # FLARESOLVERR_URL: http://flaresolverr:8191
    volumes:
      - suwayomi-data:/home/suwayomi/.local/share/Tachidesk   # library, extensions, cache
    ports:
      - "127.0.0.1:4567:4567"        # only the reverse proxy (or the LAN, see below) reaches it

volumes:
  suwayomi-data:
```

```sh
docker compose up -d
docker compose logs -f suwayomi      # wait for "Javalin ... Listening on http://0.0.0.0:4567/"
```

For a home server that only the Kobo on the same Wi-Fi uses, you can publish
`"4567:4567"` instead and connect over plain `http://<lan-ip>:4567`. Do **not** expose
plain HTTP to the internet. Basic auth sends the password with every request, and it can
be read in transit without TLS.

## 2. HTTPS on a VPS (reverse proxy)

KomaHon checks TLS certificates against its bundled CA list (`cacert.pem`).
Let's Encrypt works. Self-signed certificates are rejected. Example with
[Caddy](https://caddyserver.com/), which gets the certificate itself:

```
manga.example.org {
    reverse_proxy 127.0.0.1:4567
}
```

A sub-path works too (`handle_path /suwayomi/* { reverse_proxy 127.0.0.1:4567 }`). Then
use `https://example.org/suwayomi` as the server URL. The bridge adds the prefix to the
image URLs that the server returns.

You can put the proxy's own Basic auth in front of the server and leave Suwayomi on
`AUTH_MODE: none`. The Kobo sends the same `Authorization` header either way. Do not use
both at once with different passwords.

A VPN (Tailscale, WireGuard) with `http://100.x.y.z:4567` is also fine, because the VPN
encrypts the traffic.

## 3. Connect the Kobo

With a settings file: put the server into `mangalibrary-config.json`
(`tools/config-template.json` is the example), copy it to the top folder of the Kobo
and open KomaHon; it asks before applying and loads the server's sources. By hand:

Settings → Suwayomi server → Use your own server: enter the server URL, then the user name and password. These
are stored in the plugin settings (`suwayomi = { url=, username=, password= }`).
Optional keys:

| key | meaning |
| --- | --- |
| `auth_mode` | `"basic"` (default when a user name is set), `"ui_login"` (JWT, see below), `"none"` |
| `page_format` | e.g. `"image/jpeg"`: the server converts every page to JPEG. Useful for WebP/AVIF sources on older firmware |
| `include_nsfw` | `false` hides NSFW extensions and sources |

Then add a repository in Browse → Extensions → Extension repos. Keiyoushi is
`https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json`. The server
saves it under its canonical URL `.../index.pb`, which is expected. After that, install
extensions. Installing takes about 1–2 s per extension on the server. Each installed
source appears as `suwayomi:<source id>` with the server's display name, for example
"MangaDex (EN)".

**Check for updates** (the refresh button of the Extensions tab) asks the server to
reload its repositories and update every installed extension that has a newer version;
nothing is downloaded to the Kobo. After restoring a Mihon backup, KomaHon lists the
extensions its manga need that the server does not run yet and offers to install them,
one after another.

**Auth modes.** `basic_auth` is the recommended mode for the Kobo. `ui_login` also works.
The bridge logs in with the `login` mutation, sends `Authorization: Bearer …` (also on page
images), renews the token with `refreshToken` after 3 minutes and logs in again once if
the server reports Unauthorized. The server's default access-token lifetime is 5 minutes,
though. If a download queue holds page URLs longer than that, set
`JWT_TOKEN_EXPIRY: 1h` in the server environment. `simple_login` (cookie sessions) is not
supported.

## 4. Cloudflare-protected sources (FlareSolverr)

Some sources answer with a Cloudflare challenge. Suwayomi can solve these through
[FlareSolverr](https://github.com/FlareSolverr/FlareSolverr). Add to the compose file:

```yaml
  flaresolverr:
    image: ghcr.io/flaresolverr/flaresolverr:latest
    container_name: flaresolverr
    restart: unless-stopped
    environment:
      LOG_LEVEL: info
```

Then set `FLARESOLVERR_ENABLED: "true"` and `FLARESOLVERR_URL: http://flaresolverr:8191`
on the Suwayomi service. Solving a challenge can take 10–40 s. Each Kobo request has a
60 s limit (`http.lua`), so the first request to such a source may time out. Retry it, and
later requests reuse the cookies. A datacenter VPS IP is sometimes blocked even with
FlareSolverr. A home server avoids that.

## 5. What the bridge offers (`suwayomi.lua`)

```lua
local Suwayomi = dofile(HERE .. "suwayomi.lua")
local client = Suwayomi.new(http, Suwayomi.config(settings))   -- own server, else the KomaHon server
client:about()                          --> { name, version, build_type, ... }
client:sources()                        --> { { id, name, display_name, lang, icon_url, icon_headers,
                                        --      supports_latest, nsfw, content_warning, pkg }... }
local src = client:makeSource(entry, { filters = true })   -- CONTRACT.md v2 adapter
src:popular(http, 1); src:latest(http, 1); src:search(http, "q", 1, filters)
src:details(http, manga); src:chapters(http, manga); src:pages(http, chapter)
client:makeSources({ "en" })            --> adapters for all installed sources in those languages
client:globalSearch("query", ids)       --> per-source results; one failing source is not fatal
client:extensions({ cached = false })   --> { { pkg, name, lang, version, installed, has_update,
                                        --      obsolete, nsfw, icon_url, repo }... } (updates first)
client:installExtension(pkg); client:updateExtension(pkg); client:uninstallExtension(pkg)
client:updateExtensions()               --> { updated = { names }, failed = { "name: why" }, ext, src }
client:missingExtensions({ { id, name, lang }... })  --> { install = { { pkg, name, sources }... }, unknown }
client:repos(); client:setRepos({ url... }); client:addRepo(url); client:removeRepo(url)
client:preferences(source_id); client:setPreference(source_id, pref, value)  -- e.g. MangaDex data saver
client:library({ chapters = true })     --> { categories, entries = { { key, source, manga, categories,
                                        --      date_added, unread, chapters, read, last_page }... } }
client:setInLibrary(manga_id, bool); client:setChaptersRead({ chapter_id... }, bool)
```

* Library entries use the source's own manga and chapter URLs as ids (what Mihon stores),
  so they stay valid on another server. The server's database ids are looked up when a
  request needs them and cached as `suwayomi_id`.
* A config with `shared = true` (the KomaHon server) never sends what that server refuses:
  repository changes, uninstalling, source preferences, uploads, schema introspection.
* `details()`/`chapters()` ask the server to refresh from the source. If the source fails,
  they fall back to the server's cached copy (`stale = true` on details).
* Chapters come newest first. Upload dates are converted from milliseconds to seconds.
  If the server's chapter number disagrees with an explicit "Chapter N" in the name, the
  number from the name is used.
* Page and cover URLs point at the server (`/api/v1/manga/<id>/chapter/<index>/page/<n>`,
  `/api/v1/manga/<id>/thumbnail`). They carry the auth header in `headers` /
  `cover_headers`.

## 6. Troubleshooting

| message | cause |
| --- | --- |
| `Suwayomi rejected the login (HTTP 404)` | wrong user name/password. In basic-auth mode Suwayomi answers 404 with `WWW-Authenticate` |
| `Suwayomi: <a sentence>` after an action | the server, or a gate in front of it, refused the request and said why (HTTP 403 with a reason) |
| `No Suwayomi GraphQL API at …` | the URL is wrong, or the reverse proxy path is wrong |
| `Suwayomi: /fetchSourceManga: HTTP 403` | the source blocks the server, often Cloudflare (see section 4) |
| `HTTPS connection or timeout failed` | the server is not reachable from the Kobo, or the request took longer than 60 s |

Tests: `tools/manga-tests/suwayomi.lua` runs offline on fixtures captured from a real
server, `default_server.lua` covers the KomaHon server (both part of `run.py`). `tools/manga-tests/suwayomi_live.lua` runs the whole flow
against a running server (see the header of that file).
