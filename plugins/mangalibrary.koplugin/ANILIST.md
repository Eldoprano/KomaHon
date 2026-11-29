# Optional AniList tracking

AniList requests go directly from the Kobo to AniList over Wi-Fi. No companion
server is needed. Link a manga to the correct AniList search result, then send a
whole-number chapter progress explicitly after reading. Downloads alone do not
count as reading. Fractional chapters and specials need a count you confirm;
the plugin does not round them or guess editions.

## Obtain your own access token

1. On a phone or computer, sign in to [AniList developer settings](https://anilist.co/settings/developer).
2. Create your own application, named for example `My Kobo Manga Library`.
   Set its redirect URL to `https://anilist.co/api/v2/oauth/pin`.
3. Copy its **client ID**, then open this URL with that ID substituted:
   `https://anilist.co/api/v2/oauth/authorize?client_id=YOUR_CLIENT_ID&response_type=token`
4. Approve your own application. Copy the access token shown by the AniList
   auth-pin page. A client secret is not needed and should not be copied to the Kobo.
   To avoid typing a long token on the reader, connect the Kobo by USB and make
   a plain-text file containing **only** the token at
   `.adds/koreader/settings/mangalibrary-anilist-token.txt`. Safely eject,
   open Manga Library → Settings → **Import AniList token from USB file**. The
   plugin saves the token in its settings and removes the import file. You can
   alternatively paste it into **Set AniList access token** on the Kobo.
5. Use the account check in the plugin to verify which AniList account is linked.

This is AniList's documented [implicit grant](https://docs.anilist.co/guide/auth/implicit)
with the [auth-pin redirect](https://docs.anilist.co/guide/auth/). Token creation
requires a browser once; subsequent Kobo requests work independently. According
to the authentication documentation, tokens expire after one year and do not
have refresh tokens: repeat the flow when needed. Tokens grant broad account
access. Treat the locally saved token like a password, keep it out of shared
configuration backups, and revoke the application's access in AniList if exposed.

## What is synchronised

The plugin reads the selected manga's current progress first and sends an update
only if your confirmed whole-number count is higher. Existing list status is
left alone; a new entry starts as `CURRENT`. It never deliberately marks a manga
completed or changes scores, notes, dates, or volume counts. This is manual
chapter-progress tracking, not automatic page-position or library mirroring.
The API provides no atomic maximum operation, so avoid editing the same entry
from another device at the exact same time.

## Module contract

`anilist.lua` exports ordinary functions (dot calls):

* `search(http, query)` → up to 20 `{ id, title }` matches.
* `viewer(http, token)` → `{ id, name }`.
* `progress(http, token, media_id)` → `{ id?, progress, status?, exists }`.
* `sync(http, token, media_id, chapter)` → the same fields plus `updated`.

IDs and chapter counts must be numeric GraphQL integers. The HTTP object must
implement `post_json(url, body_table, headers_table)`, return decoded JSON, verify
HTTPS certificates, bound requests, and raise on network/HTTP failures. Requests
use the official `https://graphql.anilist.co` endpoint with bearer authentication.
The module itself neither saves tokens nor logs them; the UI owns local settings.
Errors must not result in raw request headers or credentials being logged.

Schema references: [authenticated requests](https://docs.anilist.co/guide/auth/authenticated-requests),
[media lists](https://docs.anilist.co/guide/graphql/queries/media-list),
[mutations](https://docs.anilist.co/reference/mutation), and
[list status](https://docs.anilist.co/reference/enum/medialiststatus).
