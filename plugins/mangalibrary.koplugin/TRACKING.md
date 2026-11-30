# Tracking services (AniList, MyAnimeList, Kitsu, MangaUpdates, Shikimori, Bangumi)

Mihon-style trackers for the Manga Library plugin. Every service sits behind one
interface, so the UI can show a **Tracking** sheet per manga and update progress
automatically when a chapter is finished. API usage (endpoints, GraphQL documents,
status mappings, score formats, login flows) follows Mihon's
`app/src/main/java/eu/kanade/tachiyomi/data/track/*`.

| id             | File                        | Login                           | Statuses | Score                        | Dates | Remove |
|----------------|-----------------------------|---------------------------------|----------|------------------------------|-------|--------|
| `anilist`      | `trackers/anilist.lua`      | phone (QR), or token paste (own API client) | 6        | user's AniList `scoreFormat` | yes   | yes    |
| `mal`          | `trackers/myanimelist.lua`  | phone (QR), or OAuth PKCE code (own client ID) | 6        | 0–10                         | yes   | yes    |
| `kitsu`        | `trackers/kitsu.lua`        | phone (QR + form), or e-mail + password | 6        | user's Kitsu rating system   | yes   | yes    |
| `mangaupdates` | `trackers/mangaupdates.lua` | phone (QR + form), or username + password | 5 lists  | 0, 1.0–10.0                  | no    | yes    |
| `shikimori`    | `trackers/shikimori.lua`    | phone (QR), or OAuth code (own app, oob) | 6        | 0–10                         | no    | yes    |
| `bangumi`      | `trackers/bangumi.lua`      | phone (QR), or personal access token | 5        | 0–10                         | no    | no     |

`trackers/init.lua` is the registry. `trackers/common.lua` holds shared helpers.
The old `anilist.lua` (used by `main.lua`) is unchanged and still works.
`Trackers.migrateLegacy` moves its settings onto this model.

## Data model (see CONTRACT.md)

* `settings.trackers[id]`: the credentials table returned by `T.login`, for example
  `{ token=, refresh_token=, expires=, username=, user_id=, score_format= }`,
  plus fields the user typed (`client_id`, `client_secret`, `redirect_uri`). Passwords
  are **never** stored: Kitsu and MangaUpdates swap them for tokens.
* `entry.trackers[id]`: the link to the remote title, `{ remote_id, title, url,
  total_chapters, status, progress, score, start_date, finish_date, library_id, synced }`.
  `remote_id` is a number. `library_id` is the AniList or Shikimori list-entry ID
  (a number) or the Kitsu library-entry ID (a string).
* Status keys are the same for every service: `reading`, `completed`, `on_hold`,
  `dropped`, `plan_to_read`, `rereading`. Each tracker lists the keys it supports in
  `T.statuses`. MangaUpdates labels them with its list names (Reading list, Wish list...).
* Dates are local `"YYYY-MM-DD"` strings. In `changes`, `false` clears a date.
* Scores are in the user's display scale (see `T.scoreFormat(creds)`). `0` means no score.

**Calls can refresh tokens in place** (MAL, Kitsu, Shikimori) inside
`settings.trackers[id]`. After any tracker call, save the settings and the library entry.
Calls are blocking network requests through `http:request`, so run them where the
plugin already runs network work.

## Tracker interface

Fields:

* `id`, `name`, `site`.
* `statuses`: an ordered list of `{ key, label }`.
* `score_format`: a format table. For AniList and Kitsu, where the format depends on
  the user's setting, it is a `function(creds)` that returns the table.
  `Trackers.scoreFormat(id, creds)` and `T.scoreFormat(creds)` work for every tracker.
* `needs_client_id` (AniList, MAL, Shikimori) and `needs_client_secret` (Shikimori):
  the user must type in values from their own API client. The UI may store them in any
  table it passes as `cfg`. A client ID field containing `<id>:<secret>` is split, so
  a single input box is enough (MAL "web" apps, Shikimori).
* `supports = { dates, remove, rereading, score }`.
* `login_kind`: one of the values below.
  * `"token_paste"` (AniList, Bangumi): show `login_help` and `T.loginUrl(cfg)`, then
    accept a pasted token.
  * `"oauth_pkce_code_paste"` (MAL) and `"oauth_code_paste"` (Shikimori): ask for a
    client ID first, show `T.loginUrl(cfg)`, then accept the code or the whole
    redirect address. The UI can handle every `oauth_*` kind the same way.
  * `"password"` (Kitsu, MangaUpdates): `input = { username=, password= }`.
* `login_help`: plain text for the Kobo screen (where to go on a phone, what to paste).

Score formats are `{ kind="points", min=0, max, step, decimals, unit? }` or
`{ kind="choice", min=0, max, step?, options={ {value=, label=}... } }` (AniList
POINT_3 smileys, Kitsu). `step` is set when the values are evenly spaced, so a
simple `for v = max, min, -step` picker works. Kitsu "advanced" has no `step`
(0, then 1–10 in steps of 0.5), so use `options` for it.
`Trackers.scoreOptions(fmt)` turns either kind into a picker list. The 0–100 format
has 101 entries, so a number input may suit it better.

Functions (dot calls, `http` is the plugin's `http.lua` client):

* `T.isLoggedIn(creds)` returns a boolean.
* `T.loginUrl(cfg)` returns the URL to open on a phone. MAL **writes a PKCE verifier
  and state into `cfg`** (`pkce_verifier`, `pkce_state`, `pkce_created`,
  `pkce_client`). Save `cfg` before you show the URL. A verifier younger than one hour
  for the same client ID is reused, so rebuilding the screen, or restarting KOReader
  after a USB session, keeps the URL the user already opened. A successful login
  removes these fields again.
* `T.login(http, cfg, input)` returns a new credentials table to store in
  `settings.trackers[id]`. For token and code kinds, `input` is a string or a table
  such as `{ token=, code=, verifier= }`. For MAL, `input.verifier` is used when `cfg`
  has none. The client ID and secret from `cfg` are copied into the credentials,
  because token refresh needs them.
* `T.refresh(http, creds)` (MAL, Kitsu, Shikimori) updates `creds` in place. It
  runs on its own about one hour before expiry, and once more after an HTTP 401.
* `T.refreshUser(http, creds)` (AniList, Kitsu) reloads the user's score format.
* `T.logout(http, creds)` (MangaUpdates) ends the session on the server.
  `Trackers.logout(http, id, creds)` returns what to keep (only the client IDs).
* `T.search(http, creds, query)` returns a list of `{ remote_id, title, cover_url,
  total_chapters, publishing_status, start_year, format, summary, url }`.
  `query = "id:<id>"` looks one title up directly, as in Mihon. Kitsu accepts a slug,
  MangaUpdates a base-36 URL ID. AniList, Kitsu, MangaUpdates, Shikimori and Bangumi
  search without logging in. MAL needs a login or a configured `client_id`.
* `T.get(http, creds, remote_id)` returns `{ status, progress, score, total_chapters,
  start_date, finish_date, library_id? }`. When the title is not on the user's list it
  returns `nil, { total_chapters }`.
* `T.update(http, creds, remote_id, changes, current?)` returns the new state.
  `changes` can hold `status`, `progress`, `score`, `start_date` and `finish_date`;
  fields left out are not changed. If the title is missing, it is added first, with
  status `reading` when progress > 0 and `plan_to_read` otherwise (Mihon's bind/add).
  `current` can be `nil` (read first), `false` (known to be missing) or a state from
  `T.get` (no extra request). Wrong values (fractional progress, a score out of range,
  an unknown status, a bad date) raise an error before any request is sent. Progress
  the server does not confirm is an error, never a silent success.
* `T.remove(http, creds, remote_id)` exists where the service supports it. A title
  that is not on the list counts as removed.
* `T.url(remote_id)` returns the title's web page.

Errors are plain strings such as `"MyAnimeList: HTTP 401 from api.myanimelist.net
(log in again)"`. Server text, headers, tokens, codes and passwords are never put
in error messages. Only fixed transport messages from `http.lua` pass through.

## Registry (`trackers/init.lua`)

* `Trackers.list()` returns the modules in display order. `Trackers.get(id)` returns
  one module. `Trackers.ORDER` holds the ids.
* `Trackers.isLoggedIn(id, creds)`, `Trackers.scoreFormat(id, creds)`,
  `Trackers.scoreOptions(fmt)`, `Trackers.scoreLabel(fmt, value)` and
  `Trackers.statusLabel(id, key)` are small helpers.
* `Trackers.search(http, id, creds, query, other_titles)` is the search the
  tracking sheet uses. When the title as typed finds nothing it is searched
  again in simpler forms (no leading "The", no subtitle after a colon or
  dash, no punctuation), then under `other_titles`
  (`Trackers.otherTitles(entry, id)`: the manga's alternative titles, the
  title its other trackers have, the title its address names), then by its
  last words. At most 8 requests; it returns the results of the first form
  that found any, and that form. The sheet says which form matched.
* `Trackers.bind(http, settings.trackers, entry, id, search_result, chapters_read)`
  links a search result to a manga like Mihon's bind. It reuses the user's existing
  list entry and raises its progress (and on_hold/dropped/plan_to_read → reading)
  only if the local count is higher. Otherwise it adds the title as reading, or as
  plan_to_read when nothing has been read. It stores `entry.trackers[id]` and
  returns it. It raises on errors, because it runs from a dialog.
* `Trackers.onChapterRead(http, settings.trackers, entry, chapter_number, opts?)`
  is the automatic update. It **never raises**. It returns
  `{ [id] = { updated=bool, skipped=reason?, error=msg?, state=? } }` (plus `_error`
  if the input itself was broken) and updates `entry.trackers[id]` in place.
  `opts.trackers = {"anilist"}` limits which links it updates.
* `Trackers.writeLoginFile(dir, id, url)`, `Trackers.readCodeFile(dir, id)`,
  `Trackers.loginFilePath(dir, id)` and `Trackers.codeFilePath(dir, id)` handle
  the USB files described below. `dir` is the KOReader settings directory.
* `Trackers.migrateLegacy(settings.trackers, settings.anilist_token, library)`
  moves the old `anilist_token` setting and `entry.anilist = {id,title}` links to
  the new model. It returns true when something changed and can run more than once.

### Auto-update rule (Mihon `TrackChapter` + `Tracker.update(didReadChapter)`)

For each linked and logged-in tracker, when chapter `n` is finished:

1. `n` is rounded down (10.5 counts as 10). Chapters below 1 are ignored.
2. If the stored link already has `progress >= n`, nothing is sent.
3. The remote entry is read. If the remote progress is already `>= n`, the link is
   updated from the remote entry and nothing is written. **Progress only goes up.**
4. Otherwise `progress = n` is sent, with these status changes:
   * completed stays completed;
   * reaching `total_chapters` (from the service, or the link) → `completed`, plus
     a finish date when the service supports dates and none is set (this also ends
     a reread);
   * otherwise plan_to_read, on_hold, dropped, or not on the list → `reading`;
     rereading stays rereading;
   * a start date of today is set on the first progress (remote progress was 0 or the
     title was not on the list) when the service supports dates and none is set.
5. A title the user removed on the website is added again as reading.

Scores are never changed automatically. One failing service does not stop the others.

## Logging in with your phone (every tracker)

When the build has a login relay (`login_url` in `buildconfig.local.lua`, see
`buildconfig.lua`), **Log in** opens this way first:

1. The e-reader asks the relay for a session (Wi-Fi is turned on if needed) and
   shows a QR code, the address to type instead (`example.org/api/komahon/login`),
   and a short code like `ABCD-EFGH`.
2. The user scans the QR code with the phone camera.
   - AniList, MyAnimeList, Shikimori, Bangumi: the relay sends the phone to the
     service with the server's own registered app; the user logs in and allows
     access. The relay exchanges the code (client secret, or PKCE for MAL).
   - Kitsu, MangaUpdates: the relay shows a login form on the phone; it logs in to
     the service once and drops the password. Only the token goes on.
3. The e-reader polls every 3 s and picks the token up once; the relay deletes it in
   the same step. The e-reader checks it against the service's API (`T.login` for
   AniList, `T.loginWithTokens` for the others) and stores the same
   `settings.trackers[id]` table as a manual login, plus `via_relay = true`.

Renewals: MAL (without a server secret) and Kitsu renew on the device as before
(MAL gets the relay app's client id; Kitsu uses its public client). Shikimori
(1-day tokens), Bangumi (1 week) and MAL with a server secret need the client secret,
so their creds keep `relay_url` and `T.refresh` calls the relay's `/refresh`
(`Relay.renew`). AniList tokens last a year; MangaUpdates sessions do not expire.

The relay is komahon-backend's `login/` part (PocketBase hooks): sessions and tokens
live only in its memory for at most 10 minutes, nothing is written to disk or its
request log, and no IP address is stored.

On the device each round of polling is one background job (one fork) of 30 s
(`Login.ROUND_SECONDS`); between rounds the status line updates ("Waiting for your
phone…", "Phone connected…", minutes left). Cancel, back, or **Other ways to log in**
stop it. Standby is blocked while waiting. Failures (cancelled on the phone, expired
code, too many logins) show a **Try again** button. When the server answers that a
service is not set up there, the screen switches to the manual login and stays
manual for that service until KOReader restarts (`app.relay_unavailable`).

Code: `trackers/relay.lua` (client, no UI) and `ui/tracker_login.lua`. Without a relay
the screen is the manual login below.

## Logging in on a Kobo (manual)

Long tokens and codes cannot be typed on e-ink. Two ways around that:

* **QR code:** show `T.loginUrl(cfg)` with KOReader's `ui/widget/qrmessage.lua` and
  scan it with a phone.
* **USB files:** `Trackers.writeLoginFile(settings_dir, id, url)` writes
  `.adds/koreader/settings/mangalibrary-<id>-login.txt`. With the Kobo connected
  by USB, open that file on a computer and approve access in the browser. Then save the
  token, the code or **the whole final browser address** as
  `.adds/koreader/settings/mangalibrary-<id>-token.txt`, eject the Kobo, and choose
  Import. This is the same file name the UI and ANILIST.md use. `Trackers.readCodeFile` reads the first non-empty line (it handles a BOM and
  CRLF line endings) and deletes the file. Pass the result to `T.login`.

### AniList

1. Sign in at <https://anilist.co/settings/developer> and create a client. Use any
   name. The redirect URL must be `https://anilist.co/api/v2/oauth/pin`.
2. Enter its numeric **client ID** on the Kobo. `loginUrl` is then
   `https://anilist.co/api/v2/oauth/authorize?client_id=<ID>&response_type=token`
   (the implicit grant). The client secret is not needed.
3. Approve access and copy the token from the PIN page, or the whole address
   containing `#access_token=`. Paste it or import it.
4. The plugin reads your name and **scoreFormat** (POINT_100, POINT_10_DECIMAL,
   POINT_10, POINT_5 or POINT_3). Scores are sent as `scoreRaw` (0–100) and
   converted like Mihon does. If you change the format on AniList, call
   `T.refreshUser`.

Tokens last one year and cannot be refreshed: `expires` comes from the token's `exp`
claim, and when it runs out the user logs in again.

### MyAnimeList (needs your own API client)

MAL only accepts registered apps, and a client ID cannot safely be shared, so each
user registers a free one:

1. Sign in at <https://myanimelist.net/apiconfig> and choose **Create ID**.
2. Fill in the form:
   * App Type: **other**. It gets no client secret. If you choose *web*, also enter the
     Client Secret on the Kobo.
   * App Redirect URL: `http://localhost/` (any URL works; nothing has to run there).
   * Homepage URL: any URL, for example `https://github.com/koreader/koreader`.
   * Name, description and purpose: for example "Personal KOReader manga tracking".
     Choose non-commercial.
3. Copy the **Client ID** and enter it on the Kobo. If you registered more than one
   redirect URL, also set `redirect_uri` to the one you want to use.
4. Choose Log in. The plugin creates a PKCE verifier (MAL only supports
   `code_challenge_method=plain`) and stores it with a `state` value in the settings.
   Open the URL by QR code, or with the `-login.txt` file on a computer.
5. Approve access. The browser goes to `http://localhost/?code=...&state=...` and
   shows an error page, which is expected. Copy **the whole address** into
   `mangalibrary-mal-token.txt` and import it within a few minutes. Codes expire
   quickly. The plugin checks `state`, so a code from an older attempt is refused.
6. The access token lasts about 31 days. It is refreshed with the refresh token
   automatically. When the refresh token is refused, the user logs in again.

Searching works without logging in once a client ID is set (`X-MAL-CLIENT-ID`).

### Kitsu

Enter your Kitsu e-mail address and password. They go once to
`https://kitsu.app/api/oauth/token` (password grant with Kitsu's public app client,
like Mihon) and only the tokens are kept. Tokens last about 30 days and are
refreshed automatically. If you signed up through Google or Facebook, set a
password on kitsu.app first. Scores follow your Kitsu rating system:

* simple: 4 smileys, sent as 2/8/14/20;
* regular: 0.5–5 stars, sent as 2–20;
* advanced: 1–10 in steps of 0.5, sent as 2–20.

Reading again is stored as `CURRENT` with `reconsuming = true`.

### MangaUpdates

Enter your username and password. `PUT /v1/account/login` returns a session token
and the password is not kept. Lists: Reading (0), Wish = plan to read (1), Complete
(2), Unfinished = dropped (3), On hold (4). A title in a custom list shows as
reading, and the custom list is kept unless you choose a status. The rating is
1.0–10.0 through `/v1/series/{id}/rating`; 0 deletes it. MangaUpdates has no
reading dates and no chapter total, so it is never marked completed automatically.

### Shikimori (optional)

1. Create an application at <https://shikimori.io/oauth/applications> with redirect
   URI `urn:ietf:wg:oauth:2.0:oob` and scope `user_rates`.
2. Enter its Client ID and Client Secret, or both in one field as `<id>:<secret>`.
   You can also set `app_name`, which is sent
   as the User-Agent (Shikimori asks clients to identify themselves).
3. Open the login URL and approve. Shikimori then shows a short code: type it in.

### Bangumi (optional)

Create a personal access token at <https://next.bgm.tv/demo/access-token> and paste
or import it. Bangumi has no API to remove a title from a collection.

## Security notes

* Tokens are kept in the plugin settings in plain text, like every KOReader setting.
  Keep `mangalibrary.lua` out of shared backups, and revoke access on the service's
  website if a token is exposed.
* Nothing in `trackers/` logs anything. Error strings never contain request headers
  or server replies.
* Requests use `http.lua` (verified HTTPS, size and time limits, credentials dropped on
  cross-origin redirects).

## Tests

Deterministic tests (mocked HTTP) are in `tools/manga-tests/run.py`:

```sh
python3 tools/manga-tests/run.py ~/Projects/koreader-refs/runtime/lib/koreader
# or a single file:
cd ~/Projects/koreader-refs/runtime/lib/koreader && MANGA_REPO=$REPO SDL_VIDEODRIVER=dummy \
  ./luajit -lsetupkoenv $REPO/tools/manga-tests/trackers.lua $REPO
```

Files: `trackers.lua` (registry, interface conformance, the auto-update rule, bind,
migration, USB files), `trackers_anilist.lua`, `trackers_mal.lua`,
`trackers_kitsu.lua`, `trackers_mangaupdates.lua`, `trackers_optional.lua`
(Shikimori and Bangumi), `trackers_relay.lua` (phone login client: start, polling
rounds, failures, logins from relayed tokens for all six services, renewals through
the relay for Shikimori, Bangumi and MAL) and
`tracker_login_ui.lua` (the login screen with a mocked relay: QR drawn, status line,
login saved, other logins untouched, cancel, failures, Kitsu wording, "not set up"
falls back to manual, manual fallback). The shared
mock is `trackers_mock.lua`.

The phone login end to end (not part of run.py) runs a temp PocketBase with
komahon-backend's relay hooks, mock services, a scripted phone (OAuth redirects, or
the login form for Kitsu/MangaUpdates), and the plugin's real HTTP client and tracker
code in the KOReader runtime, for all six services including relay renewals:

```sh
timeout 300 python3 tools/manga-tests/relay_e2e.py ~/Projects/koreader-refs/runtime/lib/koreader \
  /path/to/pocketbase-0.30 ~/Projects/komahon-backend
```

The live check is not part of run.py. It makes 13 requests, at most 18, in at most
150 s, with 1.5 s gaps, and needs no account:

```sh
cd ~/Projects/koreader-refs/runtime/lib/koreader && MANGA_REPO=$REPO SDL_VIDEODRIVER=dummy \
  timeout 180 ./luajit -lsetupkoenv $REPO/tools/manga-tests/trackers_live.lua $REPO
```

It runs the real searches on AniList, Kitsu, MangaUpdates (plus a base-36 `id:`
lookup), Shikimori and Bangumi through `http.lua`, and checks the parsed fields. It
also sends the real AniList, Kitsu and Shikimori list-entry documents **without any
Authorization header**: the server accepts their shape and then refuses them as
unauthenticated, and a schema error fails the check. MyAnimeList cannot be checked
live without a registered client ID, and the logged-in parts of MangaUpdates and
Bangumi cannot be checked without accounts. Those parts are covered by mocks only.
