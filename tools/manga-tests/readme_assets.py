#!/usr/bin/env python3
"""Fetch the real covers, details and one reader page used by the README
screenshots (scenario_readme.lua) from MangaDex.

Files go to ~/.cache/komahon-readme/ (or $KOMAHON_README_CACHE), outside the
repository: only the rendered screenshots are committed, not the artwork.
Re-running skips what is already there.

    python3 tools/manga-tests/readme_assets.py
"""
import json
import os
import sys
import time
import urllib.parse
import urllib.request

API = "https://api.mangadex.org"
UA = "KomaHon-readme-screenshots/1.0"
OUT = os.environ.get("KOMAHON_README_CACHE", os.path.expanduser("~/.cache/komahon-readme"))

# Library order as it appears in the grid. "open" is the manga page shot;
# "read" is the chapter and page shown under the reader menu.
MANGA = [
    ("ichigo", "840ebe1f-d1a5-4205-9dd0-58124bdda8f7", "Strawberry Marshmallow"),
    ("nhk", "6528f6fe-914d-4dab-85d6-93a86aba5a49", "Welcome to the NHK"),
    ("nichijou", "f5bf9cc3-d003-47fe-bc76-99774b2a0562", "Nichijou"),
    ("ykk", "1a69d1cc-b060-4f35-8778-4621424fe5f4", "Yokohama Kaidashi Kikou"),
    ("sentoman", "ad0e3186-34c9-40a3-af0b-c413e5f0a122", "Sen to Man"),
    ("koibumi", "6ab99945-f7f2-41d3-8060-bcfbefe32b84", "Koibumi to 13-sai no Actress"),
]
READ = ("ichigo", "3", 4)  # manga key, chapter number, page


def get(url, params=None, raw=False):
    if params:
        url += "?" + urllib.parse.urlencode(params, doseq=True)
    for attempt in range(4):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=30) as r:
                data = r.read()
            time.sleep(0.25)  # MangaDex asks for at most ~5 requests/s
            return data if raw else json.loads(data)
        except Exception as e:  # noqa: BLE001
            print(f"  retry {attempt + 1}: {e}", flush=True)
            time.sleep(2 * (attempt + 1))
    sys.exit(f"giving up on {url}")


def save(path, data):
    with open(path + ".part", "wb") as f:
        f.write(data)
    os.replace(path + ".part", path)


def chapters(mid):
    out, offset = [], 0
    while True:
        d = get(f"{API}/manga/{mid}/feed", {
            "translatedLanguage[]": ["en"], "order[chapter]": "asc", "limit": 100, "offset": offset,
            "includes[]": ["scanlation_group"], "contentRating[]": ["safe", "suggestive"]})
        for c in d["data"]:
            a = c["attributes"]
            group = next((r["attributes"]["name"] for r in c["relationships"]
                          if r["type"] == "scanlation_group" and r.get("attributes")), None)
            out.append({"id": c["id"], "chapter": a.get("chapter"), "volume": a.get("volume"),
                        "title": a.get("title"), "pages": a.get("pages"), "external": a.get("externalUrl"),
                        "date": a.get("publishAt"), "group": group})
        offset += len(d["data"])
        if offset >= d["total"] or not d["data"]:
            return out


def main():
    os.makedirs(OUT, exist_ok=True)
    meta_path = os.path.join(OUT, "meta.json")
    meta = json.load(open(meta_path)) if os.path.exists(meta_path) else {}
    for i, (key, mid, title) in enumerate(MANGA, 1):
        print(f"[{i}/{len(MANGA)}] {title}", flush=True)
        if key not in meta:
            d = get(f"{API}/manga/{mid}", {"includes[]": ["cover_art", "author"]})["data"]
            a = d["attributes"]
            rel = d["relationships"]
            cover = next(r["attributes"]["fileName"] for r in rel if r["type"] == "cover_art")
            authors = [r["attributes"]["name"] for r in rel if r["type"] == "author" and r.get("attributes")]
            meta[key] = {
                "id": mid, "title": title, "author": ", ".join(authors), "status": a.get("status"),
                "description": (a.get("description") or {}).get("en", ""),
                "genres": [t["attributes"]["name"]["en"] for t in a.get("tags", [])
                           if t["attributes"]["group"] in ("genre", "theme")][:6],
                "cover_file": cover, "chapters": chapters(mid),
            }
            json.dump(meta, open(meta_path, "w"), indent=1, ensure_ascii=False)
        cover_path = os.path.join(OUT, key + ".jpg")
        if not os.path.exists(cover_path):
            save(cover_path, get(f"https://uploads.mangadex.org/covers/{mid}/{meta[key]['cover_file']}.512.jpg", raw=True))
        print(f"  {len(meta[key]['chapters'])} chapters, cover ok", flush=True)

    key, number, page = READ
    # The reader page keeps no extension: the scenario sniffs the image type.
    page_path = os.path.join(OUT, f"{key}-ch{number}-p{page}")
    if not os.path.exists(page_path):
        chap = next(c for c in meta[key]["chapters"] if c["chapter"] == number and not c["external"] and c["pages"])
        home = get(f"{API}/at-home/server/{chap['id']}")
        name = home["chapter"]["data"][page - 1]
        save(page_path, get(f"{home['baseUrl']}/data/{home['chapter']['hash']}/{name}", raw=True))
    print(f"reader page ok: {page_path}", flush=True)
    print(f"assets in {OUT}", flush=True)


if __name__ == "__main__":
    main()
