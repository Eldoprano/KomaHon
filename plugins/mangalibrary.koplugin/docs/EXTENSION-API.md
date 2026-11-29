# Using the extension server from other apps

Manga Library gets its sources from two kinds of server. Both are plain,
self-hosted services, and neither is tied to this plugin:

1. **Suwayomi-Server** runs the real Mihon/Keiyoushi extension APKs and
   offers them over a GraphQL API. Any client that speaks HTTP can use every
   Mihon extension this way. This is the universal route.
2. **A static Lua extension repo** (`index.json` plus Lua files). Only useful
   to clients that run Lua source adapters like this plugin does.

On top of Suwayomi, the reference deployment adds an AVIF-to-JPEG proxy and a
timer that keeps extensions updated.

The GraphQL API is Suwayomi's own. It is documented and versioned upstream
([Suwayomi-Server](https://github.com/Suwayomi/Suwayomi-Server)); this page
lists the operations this plugin uses, tested against **v2.4.2373**. Field
names changed between server generations (see the end of this page).

Setting up the server: [SUWAYOMI.md](../SUWAYOMI.md) (docker, reverse proxy,
auth) and the reference deployment in [SYNC.md](../SYNC.md#reference-deployment-debian-vps-2-gb-ram)
with the units in [`tools/suwayomi-vps/`](../../../tools/suwayomi-vps/).

## 1. Suwayomi GraphQL

### Endpoint and auth

Every operation is a `POST` to `<server>/api/graphql` with a JSON body
`{"query": "...", "variables": {...}}`. Responses are
`{"data": {...}}` or `{"errors": [{"message": ...}]}`.

With `AUTH_MODE` / `authMode = BASIC_AUTH`, send HTTP Basic auth on every
request, including image requests. A wrong password gives **HTTP 404 with a
`WWW-Authenticate` header**, not 401. `UI_LOGIN` (JWT from the `login`
mutation, renewed with `refreshToken`) also works; access tokens live
5 minutes by default.

Use HTTPS, or a LAN/VPN address. Basic auth sends the password with every
request.

The examples use these shell variables and `jq`:

```sh
SUWA=https://suwayomi.example.org      # your Suwayomi server (with a sub-path if it has one)
AUTH='user:password'                   # BASIC_AUTH login

gql() {  # gql QUERY [VARIABLES_JSON]
  local vars=${2:-"{}"}
  jq -n --arg q "$1" --argjson v "$vars" '{query: $q, variables: $v}' |
    curl -sS -u "$AUTH" -H 'Content-Type: application/json' --data-binary @- "$SUWA/api/graphql"
}

gql '{aboutServer{name version buildType}}'
```

### Id types

- Source ids are `LongString` (64-bit). Send and store them as **strings**;
  they do not fit in a double.
- Manga and chapter ids are `Int`. They are database ids of that server
  only; see section 5 for ids that survive a server change.
- Timestamps are `LongString`, usually milliseconds.

### Extension repositories

```sh
gql '{extensionStores{nodes{indexUrl name}}}'
gql 'mutation($u:String!){addExtensionStore(input:{indexUrl:$u}){extensionStore{indexUrl name}}}' \
    '{"u":"https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json"}'
gql 'mutation($u:String!){removeExtensionStore(input:{indexUrl:$u}){extensionStore{indexUrl}}}' '{"u":"..."}'
```

The server stores Keiyoushi under its canonical URL (`.../index.pb`); use
the URL it returns when removing.

### Extensions: list, install, update, uninstall

```sh
# Re-read the repositories, then list (slow: downloads the indexes)
gql 'mutation{fetchExtensions(input:{}){extensions{pkgName name lang versionName isInstalled hasUpdate isObsolete contentWarning iconUrl storeIndexUrl}}}'

# What the server already knows, no download
gql '{extensions{nodes{pkgName name lang versionName isInstalled hasUpdate}}}'

# Install / update / uninstall by package name
gql 'mutation($id:String!,$p:UpdateExtensionPatchInput!){updateExtension(input:{id:$id,patch:$p}){extension{pkgName versionName isInstalled}}}' \
    '{"id":"eu.kanade.tachiyomi.extension.en.mangapill","p":{"install":true}}'
#   "p": {"update": true}   or   "p": {"uninstall": true}
```

Installing downloads and converts the APK on the server; it takes a second
or two per extension.

To install the extension behind a given source id (for example a manga
synced from a phone): list extensions, pick the one whose `name` matches the
source name, install it, then check that `sources` now contains that id.
Uninstall it again if it does not. The plugin does this in
`Suwayomi:installForSource`.

### Sources

```sh
gql '{sources{nodes{id name lang displayName iconUrl supportsLatest isConfigurable contentWarning extension{pkgName name versionName}}}}'
```

Source `0` is Suwayomi's "Local source" (files on the server).

Filters and per-source settings:

```sh
gql 'query($id:LongString!){source(id:$id){filters{__typename ...on SelectFilter{name values} ...on CheckBoxFilter{name} ...on TriStateFilter{name} ...on SortFilter{name values} ...on GroupFilter{name}}}}' '{"id":"<source id>"}'
gql 'query($id:LongString!){source(id:$id){preferences{__typename ...on SwitchPreference{key title switchValue:currentValue} ...on ListPreference{key title entries entryValues listValue:currentValue}}}}' '{"id":"<source id>"}'
# change one (position = 0-based index in the preferences list):
gql 'mutation($s:LongString!,$c:SourcePreferenceChangeInput!){updateSourcePreference(input:{source:$s,change:$c}){preferences{__typename}}}' \
    '{"s":"<source id>","c":{"position":3,"switchState":true}}'
```

Fields such as `default` and `currentValue` have a different type in each
fragment, and GraphQL rejects one name with two types. Alias them
(`selectDefault:default`, `switchValue:currentValue`, ...) when you request
several kinds in one query. `suwayomi.lua` (`FILTER_FIELDS`, `PREF_FIELDS`,
`PREF_KIND`) has the full fragments and the change field for each kind.

### Browse and search

```sh
gql 'mutation($s:LongString!,$t:FetchSourceMangaType!,$p:Int!,$q:String,$f:[FilterChangeInput!]){
  fetchSourceManga(input:{source:$s,type:$t,page:$p,query:$q,filters:$f}){
    hasNextPage mangas{id title url realUrl thumbnailUrl inLibrary sourceId}}}' \
  '{"s":"<source id>","t":"POPULAR","p":1}'
#   "t": "LATEST", or "SEARCH" with "q": "frieren"
#   filters (position = 0-based index in the filter list):
#   [{"position": 2, "selectState": 1}, {"position": 5, "groupChange": {"position": 0, "triState": "INCLUDE"}}]
```

`url` is the source's own manga path (what Mihon stores); `realUrl` is the
web page; `id` is the server's database id.

### Manga details and chapters

```sh
# Refresh from the source, then return
gql 'mutation($id:Int!){fetchMangaAndChapters(input:{id:$id,fetchManga:true,fetchChapters:false}){
  manga{id title author artist description genre status thumbnailUrl initialized}}}' '{"id":42}'
gql 'mutation($id:Int!){fetchMangaAndChapters(input:{id:$id,fetchManga:false,fetchChapters:true}){
  chapters{id name url chapterNumber uploadDate scanlator sourceOrder pageCount isRead lastPageRead isBookmarked}}}' '{"id":42}'

# Cached copies (no request to the source); useful when the source is down
gql 'query($id:Int!){manga(id:$id){id title initialized}}' '{"id":42}'
gql 'query($id:Int!){chapters(condition:{mangaId:$id}){nodes{id name url chapterNumber sourceOrder}}}' '{"id":42}'
```

`sourceOrder` counts from the oldest chapter (1 = oldest). `chapterNumber`
can be wrong when a chapter name contains other digits; the plugin prefers an
explicit "Chapter N" in the name.

### Pages and images

```sh
gql 'mutation($id:Int!){fetchChapterPages(input:{chapterId:$id}){pages chapter{id pageCount}}}' '{"id":405}'
# -> "pages": ["/api/v1/manga/1/chapter/405/page/0", ...]

curl -sS -u "$AUTH" -o 000.jpg "$SUWA/api/v1/manga/1/chapter/405/page/0"
curl -sS -u "$AUTH" -o cover.jpg "$SUWA/api/v1/manga/1/thumbnail"
```

- Page, thumbnail and icon URLs are server-relative. Prefix them with the
  server base. If a reverse proxy adds a path prefix the server does not
  know about, add that prefix too.
- Image requests need the same auth header.
- `fetchChapterPages(input:{chapterId:$id, format:"image/jpeg"})` asks the
  server to convert pages (URLs get `?format=image%2Fjpeg`). In our tests it
  did not convert AVIF; use the proxy in section 2 for that.
- The server fetches the images from the source with the extension's
  headers and cookies, so clients need no source-specific logic.

### Read state and library

```sh
gql 'mutation($ids:[Int!]!,$r:Boolean!){updateChapters(input:{ids:$ids,patch:{isRead:$r}}){chapters{id}}}' '{"ids":[405,406],"r":true}'
gql 'mutation($id:Int!,$v:Boolean!){updateManga(input:{id:$id,patch:{inLibrary:$v}}){manga{id inLibrary}}}' '{"id":42,"v":true}'
gql '{mangas(condition:{inLibrary:true}){nodes{id title sourceId url unreadCount categories{nodes{id name}}}}}'
```

### Find a manga by its Mihon URL

```sh
gql 'query($s:LongString!,$u:String!){mangas(condition:{sourceId:$s,url:$u}){nodes{id}}}' \
    '{"s":"<source id>","u":"/manga/1234/some-title"}'
gql 'query($u:String!){chapters(condition:{url:$u}){nodes{id manga{sourceId}}}}' '{"u":"/chapters/5678"}'
```

Chapter URLs are not unique across sources; check `manga.sourceId`.

### Create a manga the server has never seen

Suwayomi has no "add by URL" call. The plugin uploads a backup that holds
only that manga, through the `restoreBackup` mutation, then looks the manga
up by URL as above.

1. Build a one-manga `.tachibk` (gzip of a protobuf `Backup`). Set
   `favorite` to **false explicitly**: Mihon's default is `true`, and the
   manga would land in the server's library.

   ```python
   import gzip

   def varint(n):
       out = bytearray()
       while True:
           b, n = n & 0x7F, n >> 7
           out.append(b | (0x80 if n else 0))
           if not n:
               return bytes(out)

   def field(num, wire, payload): return varint(num << 3 | wire) + payload
   def text(num, s): b = s.encode(); return field(num, 2, varint(len(b)) + b)
   def message(num, body): return field(num, 2, varint(len(body)) + body)

   def one_manga_backup(source_id: int, url: str, title: str, source_name: str) -> bytes:
       manga = (field(1, 0, varint(source_id)) + text(2, url) + text(3, title)
                + field(100, 0, b"\x00"))                  # BackupManga.favorite = false
       source = text(1, source_name) + field(2, 0, varint(source_id))
       return gzip.compress(message(1, manga) + message(101, source))  # backupManga, backupSources
   ```

   Field numbers are Mihon's (`backup.lua` lists them). This snippet was
   checked by decoding its output with `backup.lua`.

2. Upload it as a GraphQL multipart request. Under `BASIC_AUTH` the server
   expects the **CSRF cookies it set earlier** (`JSESSIONID`,
   `suwayomi-basic-csrf`) on multipart uploads. Make any request first with a
   cookie jar, then send the cookies along:

   ```sh
   jar=$(mktemp)
   curl -sS -u "$AUTH" -c "$jar" -H 'Content-Type: application/json' \
     -d '{"query":"{aboutServer{version}}"}' "$SUWA/api/graphql" >/dev/null

   curl -sS -u "$AUTH" -b "$jar" "$SUWA/api/graphql" \
     --form-string 'operations={"query":"mutation($b:Upload!){restoreBackup(input:{backup:$b}){id status{state}}}","variables":{"b":null}}' \
     --form-string 'map={"0":["variables.b"]}' \
     -F '0=@one.tachibk;type=application/octet-stream'
   # -> {"data":{"restoreBackup":{"id":"...","status":{"state":...}}}}
   ```

3. Poll until done, then find the manga by URL:

   ```sh
   gql 'query($id:String!){restoreStatus(id:$id){state}}' '{"id":"<restore id>"}'   # SUCCESS / FAILURE
   ```

The restore only creates the row; refresh details and chapters with
`fetchMangaAndChapters` afterwards. The extension for that source must be
installed on the server.

### Older servers

The plugin probes the schema once with
`{__type(name:"Mutation"){fields{name}}}`. Servers v2.0 to v2.2 have no
extension stores (`settings{extensionRepos}` and `setSettings` instead), use
`isNsfw` instead of `contentWarning`, `versionCode` instead of
`versionCodeLong`, `repo` instead of `storeIndexUrl`, and `fetchManga` /
`fetchChapters(input:{mangaId})` instead of `fetchMangaAndChapters`. This path
was only tested offline.

## 2. AVIF to JPEG proxy (optional)

Some sources serve only AVIF (Hitomi, for example). KOReader cannot decode
it, and Suwayomi did not convert it in our tests.
[`tools/suwayomi-vps/suwayomi-jpeg-proxy`](../../../tools/suwayomi-vps/suwayomi-jpeg-proxy)
is a small Python server for that:

- Listens on `127.0.0.1:4568`, forwards to Suwayomi on `127.0.0.1:4567`.
- Accepts only `/api/v1/...` paths. It passes the client's `Authorization`
  and `Cookie` headers to Suwayomi, so Suwayomi still checks the login.
- Converts AVIF to JPEG with `avifdec` (Debian package `libavif-bin`,
  quality 82, about 0.1 s a page). Everything else passes through unchanged.
- Images up to 32 MB.

Expose it under `/jpeg/` with the prefix stripped, for example in Caddy:

```
suwayomi.example.org {
    handle_path /jpeg/* {
        reverse_proxy 127.0.0.1:4568
    }
    reverse_proxy 127.0.0.1:4567
}
```

A client then fetches `<server>/jpeg/api/v1/manga/1/chapter/405/page/0`
instead of `<server>/api/v1/...`. The plugin does this when `avif_proxy` is
true and keeps the direct URL as a fallback. Run it with
`suwayomi-jpeg-proxy.service` (user `suwayomi`, 200 MB memory cap).

## 3. Automatic extension updates (optional)

[`suwayomi-update-extensions`](../../../tools/suwayomi-vps/suwayomi-update-extensions)
reads the Basic auth login from Suwayomi's `server.conf`, runs
`fetchExtensions`, and calls `updateExtension(... patch:{update:true})` for
each installed extension with `hasUpdate`. It prints one line per extension
and exits non-zero if any update failed.

`suwayomi-update-extensions.timer` runs it 10 minutes after boot and then
every 6 hours (with up to 15 minutes random delay). Check it with
`journalctl -u suwayomi-update-extensions`. Clients then always get current
extensions without managing updates themselves.

Install, assuming the paths used in the unit files:

```sh
sudo install -m 755 tools/suwayomi-vps/suwayomi-update-extensions /usr/local/bin/
sudo install -m 644 tools/suwayomi-vps/suwayomi-update-extensions.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now suwayomi-update-extensions.timer
```

The script expects `server.conf` at `/var/lib/suwayomi/data/server.conf`;
edit `CONF` for another data directory.

## 4. Static Lua extension repo

The plugin's own extension server is a folder of static files built by
`tools/build_extension_repo.py`. Full description:
[EXTENSION-SERVER.md](../EXTENSION-SERVER.md). In short, `index.json` is a
list of entries:

```json
{ "id": "asurascans", "name": "Asura Scans", "lang": "en", "version": 1, "nsfw": false,
  "file": "catalog/asurascans.lua", "path": "catalog/asurascans.lua", "sha256": "...",
  "deps": [ { "path": "sources/lib/html.lua", "sha256": "..." } ] }
```

- `file` is relative to `index.json`, absolute (`/...`), or a full URL.
- Clients must check every file against its `sha256` before using it, and
  offer an update only when `version` goes up.
- The files are Lua source adapters following [CONTRACT.md](../CONTRACT.md)
  (`popular`, `latest`, `search`, `details`, `chapters`, `pages`). Another
  app can reuse them only if it can run Lua with that `http` object; for
  everything else, use Suwayomi.

## 5. Ids that work across apps and servers

**Mihon source id.** Every Mihon source has a 64-bit id derived from its
name, language and version:

```python
import hashlib

def mihon_source_id(name: str, lang: str, version_id: int = 1) -> int:
    digest = hashlib.md5(f"{name.lower()}/{lang}/{version_id}".encode()).digest()
    return int.from_bytes(digest[:8], "big") & 0x7FFFFFFFFFFFFFFF

mihon_source_id("MangaDex", "en")   # 2499283573021220255
```

This is the same rule as Mihon's `HttpSource` and `Backup.sourceId` in
[`backup.lua`](../backup.lua). Suwayomi reports the same ids in
`sources{nodes{id}}`. Some extensions override the id with a fixed number,
so prefer the id the server or backup gives you, and use the formula only to
predict one.

**Manga and chapter ids.** Use the source's own relative URLs (Suwayomi's
`url` field, Mihon's `SManga.url` / `SChapter.url`) together with the
source id as the stable key. They are what Mihon backups and SyncYomi
carry, so a manga synced from a phone and the same manga browsed through
Suwayomi match. Suwayomi's numeric ids are local to one server database;
treat them as a cache and look them up again by URL (section 1) after a
server change. The plugin stores library entries as
`suwayomi:<source id>` + URL and caches the numeric id as `suwayomi_id`.

When an extension changes its URL scheme, old chapter URLs stop matching.
The plugin then carries read marks over by chapter number, like Mihon's
migration.
