# Native source adapters

`weebcentral.lua` is a modified Lua adaptation of endpoint and parsing logic from
the Keiyoushi extensions-source project's WeebCentral extension:
https://github.com/keiyoushi/extensions-source/tree/main/src/en/weebcentral

Original project contributors retain their copyrights. The original source is
licensed under the Apache License, Version 2.0. A copy is included as
`LICENSE-WeebCentral.txt`. Changes: Kotlin/Android code replaced by a small native
KOReader Lua adapter; search, chapter listing and page URL discovery only.
No APK bytecode, Android runtime, browser challenge solver or downloaded artwork
is included. Current upstream logic was inspected on 2026-09-26; this is not a
claim of parity with the user's historical APK version 1.6.25.

Live WeebCentral testing from the development network returned a Cloudflare block.
Synthetic parser tests pass, but this adapter's end-to-end operation is unverified
and depends on the site accepting the Kobo's connection without a browser challenge.

`mangadex.lua` uses the official API documented at
https://api.mangadex.org/docs/ and https://api.mangadex.org/docs/static/api.yaml.
It lists English chapters with actual hosted pages, excludes external-only and
unavailable chapters, follows feed pagination, and prefers Data Saver images.
Image URLs expire after 15 minutes and must be refreshed when resuming downloads.

Validation on 2026-09-26: 24 deterministic fixture checks passed using the
official KOReader Linux LuaJIT runtime and its HTML parser. A live MangaDex smoke
using this plugin's HTTPS client searched for `Yotsuba`, listed 89 English hosted
chapters for the first result (`Kimi wa Yotsuba no Clover`), and discovered 20
page URLs for one chapter. A follow-up bounded smoke downloaded exactly one
page through the plugin's HTTPS client and packaged it with `Download.run` as a
one-page CBZ under `/tmp`; the archive CRC and image decoding were independently
checked. No artwork is bundled with the plugin. The repeatable script is
`tools/manga-tests/live_smoke.lua`; its default mode fetches metadata only, and
`--download-one-page` enables the single-page check. A separate
`One Piece` chapter advertised by its feed returned HTTP 404 from the image-server
endpoint, so feed presence alone does not guarantee that a chapter is available.
These are development-machine checks; the Kobo hardware is not yet tested.
