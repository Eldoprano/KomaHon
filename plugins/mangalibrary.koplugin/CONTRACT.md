# Manga Library internal contracts (v2)

Shared by sources, the Suwayomi bridge, backup/sync and trackers. UI code lives in
`main.lua`, `ui/*.lua` and is owned by the UI work; other modules must not
require UI widgets so they stay testable with plain LuaJIT + the KOReader runtime.

## HTTP client (`http.lua`)

Every network function receives an `http` object. It runs blocking in a forked
subprocess on device, so source code may simply call it synchronously.

```lua
http:get(url, headers)                 --> body string (max 8 MiB), HTTPS only
http:json(url)                         --> decoded table
http:post_json(url, table, headers)    --> decoded table (set Content-Type yourself)
http:post_form(url, fields, headers, opts) --> body string (x-www-form-urlencoded)
http:json_opts(url, headers, opts)     --> decoded table with options below
http:request{ url=, method="GET|POST|PUT|PATCH|DELETE", headers=, body=,
              max_bytes=, allow_http=bool, ok_codes={200,201,204}, full=bool }
    --> body string, or { body=, code=, headers= } when full=true
http:download(url, path, headers, max_bytes, on_retry, opts) --> content-type
HTTP.decode_json(str), HTTP.form_encode(tbl)
```

* Non-200 (or not in `ok_codes`) raises `"HTTP <code> from <host>"`.
* `allow_http=true` only for user-configured servers (Suwayomi, SyncYomi, Komga…).
* Authorization/Cookie headers are dropped on cross-origin redirects.
* Responses are not gzip-decoded; `Accept-Encoding: identity` is always sent.
* Errors are Lua errors (strings). Use `pcall` where a partial result is fine.

## Source adapter (`sources/*.lua`, `catalog/*.lua`)

A source file returns a table. Required fields: `id` (stable, lowercase,
`[a-z0-9_.-]`), `name`, `lang` (ISO code or "all"), `version` (integer, bump on
change). Optional: `nsfw` (bool), `base_url`, `supports_latest` (bool),
`description`, `filters` (see below), `rate_limit` (seconds between requests).

```lua
source:popular(http, page)              --> { items = {Item...}, has_next = bool }
source:latest(http, page)               --> same  (only if supports_latest)
source:search(http, query, page, filters) --> same; query "" may behave like popular
source:details(http, manga)             --> Details (optional but strongly wanted)
source:chapters(http, manga)            --> { Chapter... }  newest first or any order
source:pages(http, chapter)             --> { { url=, headers=, key= }... }
```

* `Item` = `{ id = "stable-id" (string), title =, url =, cover_url =, cover_headers = {} }`
* `Details` = `{ title=, author=, artist=, description=, genres = {"..."},
  status = "ongoing"|"completed"|"hiatus"|"cancelled"|"publishing_finished"|"unknown",
  cover_url=, url=, nsfw = true|false|nil }` (`nsfw`: the manga itself is
  adult content, e.g. MangaDex's erotica/pornographic rating; KomaHon then
  never leaves its page on the sleep screen)
* `Chapter` = `{ id = "stable-id" (string), title =, url =, number = float|nil,
  date_upload = unix seconds|nil, scanlator = string|nil }`
* Page images must be JPEG/PNG/GIF/WebP. Headers such as Referer go in `headers`.
* `key` (optional): a name for the page that stays the same when its `url`
  changes between calls (temporary image servers, signed links). A resumed
  download keeps the pages it already has by `key`, else by `url`.
* `id` values are persisted: never derive them from list position.
* Never fetch or execute remote Lua code from a source.
* `filters` (optional): `{ { key="sort", name="Sort", type="select", options={{"Popular","popular"},...}, default=1 },
  { key="genre", name="Genres", type="multi", options={{"Action","1"},...} },
  { key="status", name="Status", type="select", options=... } }` — search
  receives `filters = { sort = "popular", genre = {"1","4"} }`.

## Library model (persisted in `mangalibrary.lua` LuaSettings, key `library`)

```lua
library["<source_id>:<manga_id>"] = {
  source = "<source_id>",
  manga = { id=, title=, url=, cover_url=, author=, artist=, description=,
            genres={}, status= },
  favorite = true,               -- in library (false/nil = browsed only)
  date_added = unix seconds,
  categories = { "Name", ... },  -- names from settings key `categories`
  chapters = { Chapter... },     -- last fetched list, plus fields below
  -- per-chapter state keyed by tostring(chapter.id):
  read = { [id] = true },
  bookmarks = { [id] = true },
  last_page = { [id] = page_number },
  downloads = { [id] = { path=, volume_member= } },  -- volume_member: chapter inside an old merged volume CBZ (no longer created, still readable)
  history = { chapter_id=, time=unix seconds },
  last_update = unix seconds, new_chapters = { [id] = unix seconds },
  trackers = { anilist = { remote_id=, title=, status=, progress=, score=,
               total_chapters=, url= }, mal = {...}, kitsu = {...}, mangaupdates = {...} },
  viewer = nil|"ltr"|"rtl"|"vertical"|"webtoon",   -- per-manga reader override
}
settings `categories` = { "Name", ... } (ordered; "Default" is implicit)
settings `extension_repos` = { "https://.../index.json" }
settings `suwayomi` = { url=, username=, password= }
settings `trackers` = { anilist = { token= , expires= }, mal = {...}, ... }
```

## Module rules

* Pure modules return a table; no globals; `local X = dofile(HERE .. "x.lua")`
  pattern for siblings (`HERE` from `debug.getinfo(1,"S").source`).
* Long work prints progress with flush (`io.stdout:flush()`).
* Tests go in `tools/manga-tests/<name>.lua`, run with the KOReader runtime:
  `cd ~/Projects/koreader-refs/runtime/lib/koreader && ./luajit -lsetupkoenv <test> <repo>`
  (see `tools/manga-tests/run.py`; add new test names to its list).
