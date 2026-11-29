#!/usr/bin/env python3
"""Independent check of .tachibk files written by backup.lua.

Pure-Python protobuf reader (no google.protobuf) with the field numbers and
Kotlin types transcribed from Mihon's app/.../data/backup/models/*.kt:
kotlinx.serialization ProtoBuf writes Long/Int/Boolean/enum as varints,
Float as fixed32, String/ByteArray/messages/lists as length-delimited, and
fails decoding when a field without a default value is missing. This script
validates wire types, required fields and values, so the Lua encoder is not
only tested against its own decoder.

usage: backup_check.py FIXTURE EXPORT NATIVE EXPECT_JSON
       backup_check.py --generic A.tachibk [B.tachibk]   (B: same chapter state as A)
"""
import gzip
import json
import struct
import sys

V, F64, LEN, F32 = 0, 1, 2, 5

# name, wire, kind ('int', 'bool', 'float', 'str', 'bytes', msg schema), repeated, required
CHAPTER = {
    1: ("url", LEN, "str", False, True), 2: ("name", LEN, "str", False, True),
    3: ("scanlator", LEN, "str", False, False), 4: ("read", V, "bool", False, False),
    5: ("bookmark", V, "bool", False, False), 6: ("lastPageRead", V, "int", False, False),
    7: ("dateFetch", V, "int", False, False), 8: ("dateUpload", V, "int", False, False),
    9: ("chapterNumber", F32, "float", False, False), 10: ("sourceOrder", V, "int", False, False),
    11: ("lastModifiedAt", V, "int", False, False), 12: ("version", V, "int", False, False),
    13: ("memo", LEN, "bytes", False, False),
}
HISTORY = {1: ("url", LEN, "str", False, True), 2: ("lastRead", V, "int", False, True),
           3: ("readDuration", V, "int", False, False)}
TRACKING = {
    1: ("syncId", V, "int", False, True), 2: ("libraryId", V, "int", False, True),
    3: ("mediaIdInt", V, "int", False, False), 4: ("trackingUrl", LEN, "str", False, False),
    5: ("title", LEN, "str", False, False), 6: ("lastChapterRead", F32, "float", False, False),
    7: ("totalChapters", V, "int", False, False), 8: ("score", F32, "float", False, False),
    9: ("status", V, "int", False, False), 10: ("startedReadingDate", V, "int", False, False),
    11: ("finishedReadingDate", V, "int", False, False), 12: ("private", V, "bool", False, False),
    100: ("mediaId", V, "int", False, False),
}
MANGA = {
    1: ("source", V, "int", False, True), 2: ("url", LEN, "str", False, True),
    3: ("title", LEN, "str", False, False), 4: ("artist", LEN, "str", False, False),
    5: ("author", LEN, "str", False, False), 6: ("description", LEN, "str", False, False),
    7: ("genre", LEN, "str", True, False), 8: ("status", V, "int", False, False),
    9: ("thumbnailUrl", LEN, "str", False, False), 13: ("dateAdded", V, "int", False, False),
    14: ("viewer", V, "int", False, False), 16: ("chapters", LEN, CHAPTER, True, False),
    17: ("categories", V, "int", True, False), 18: ("tracking", LEN, TRACKING, True, False),
    100: ("favorite", V, "bool", False, False), 101: ("chapterFlags", V, "int", False, False),
    103: ("viewer_flags", V, "int", False, False), 104: ("history", LEN, HISTORY, True, False),
    105: ("updateStrategy", V, "int", False, False), 106: ("lastModifiedAt", V, "int", False, False),
    107: ("favoriteModifiedAt", V, "int", False, False),
    108: ("excludedScanlators", LEN, "str", True, False), 109: ("version", V, "int", False, False),
    110: ("notes", LEN, "str", False, False), 111: ("initialized", V, "bool", False, False),
    112: ("memo", LEN, "bytes", False, False), 113: ("nextUpdate", V, "int", False, False),
}
CATEGORY = {1: ("name", LEN, "str", False, True), 2: ("order", V, "int", False, False),
            3: ("id", V, "int", False, False), 100: ("flags", V, "int", False, False),
            601: ("version", V, "int", False, False), 602: ("uid", V, "int", False, False),
            603: ("lastModifiedAt", V, "int", False, False)}
SOURCE = {1: ("name", LEN, "str", False, False), 2: ("sourceId", V, "int", False, True)}
BACKUP = {1: ("backupManga", LEN, MANGA, True, False),
          2: ("backupCategories", LEN, CATEGORY, True, False),
          101: ("backupSources", LEN, SOURCE, True, False)}
# Known optional top-level sections we do not model (Mihon 104-106, SY 600+).
ALLOWED_UNKNOWN = {104, 105, 106, 600, 601, 800, 11000}


def varint(buf, pos):
    result = shift = 0
    while True:
        if pos >= len(buf):
            raise ValueError("truncated varint")
        b = buf[pos]
        pos += 1
        result |= (b & 0x7F) << shift
        if b < 0x80:
            return result, pos
        shift += 7
        if shift >= 70:
            raise ValueError("varint too long")


def signed64(u):
    return u - (1 << 64) if u >= (1 << 63) else u


def parse(buf, schema, path, unknown, missing=None):
    msg, pos = {}, 0
    while pos < len(buf):
        tag, pos = varint(buf, pos)
        num, wire = tag >> 3, tag & 7
        assert num > 0, f"{path}: field number 0"
        if wire == V:
            raw, pos = varint(buf, pos)
            payload = raw
        elif wire == F64:
            payload = buf[pos:pos + 8]; pos += 8
        elif wire == F32:
            payload = buf[pos:pos + 4]; pos += 4
        elif wire == LEN:
            n, pos = varint(buf, pos)
            payload = buf[pos:pos + n]
            assert len(payload) == n, f"{path}: truncated field {num}"
            pos += n
        else:
            raise AssertionError(f"{path}: unsupported wire type {wire}")
        spec = schema.get(num)
        if spec is None:
            unknown.add((path, num))
            continue
        name, want, kind, repeated, _ = spec
        if repeated and kind in ("int", "bool") and wire == LEN:
            values, p = [], 0  # packed
            while p < len(payload):
                v, p = varint(payload, p)
                values.append(signed64(v))
            msg.setdefault(name, []).extend(values)
            continue
        assert wire == want, f"{path}.{name}: wire type {wire}, Mihon expects {want}"
        if isinstance(kind, dict):
            value = parse(payload, kind, f"{path}.{name}", unknown, missing)
        elif kind == "int":
            value = signed64(payload)
        elif kind == "bool":
            assert payload in (0, 1), f"{path}.{name}: bool varint {payload}"
            value = bool(payload)
        elif kind == "float":
            value = struct.unpack("<f", payload)[0]
        elif kind == "str":
            value = payload.decode("utf-8")  # raises on invalid UTF-8
        else:
            value = bytes(payload)
        if repeated:
            msg.setdefault(name, []).append(value)
        else:
            msg[name] = value
    for num, (name, _, _, _, required) in schema.items():
        if required and name not in msg:
            if missing is None:
                raise AssertionError(f"{path}: required field {name} ({num}) missing; Mihon would reject")
            missing.add(f"{path}.{name}")
    return msg


def load(path):
    with open(path, "rb") as fh:
        raw = fh.read()
    assert raw[:2] == b"\x1f\x8b", f"{path}: not gzip"
    data = gzip.decompress(raw)
    unknown = set()
    backup = parse(data, BACKUP, "Backup", unknown)
    bad = {u for u in unknown if not (u[0] == "Backup" and u[1] in ALLOWED_UNKNOWN)
           and not (u[0] == "Backup.backupManga" and u[1] in ALLOWED_UNKNOWN)}
    assert not bad, f"{path}: unexpected unknown fields {sorted(bad)}"
    return backup, unknown


def chapter_state(backup):
    out = {}
    for m in backup.get("backupManga", []):
        for c in m.get("chapters", []):
            out[(m["source"], m["url"], c["url"])] = (
                c.get("read", False), c.get("bookmark", False), c.get("lastPageRead", 0),
                c.get("name"), round(c.get("chapterNumber", 0.0), 4))
    return out


def generic(paths):
    """Validate any .tachibk files (wire types, required fields) and compare chapter state."""
    states = []
    for index, path in enumerate(paths):
        with open(path, "rb") as fh:
            raw = fh.read()
        data = gzip.decompress(raw) if raw[:2] == b"\x1f\x8b" else raw
        unknown = set()
        # the first file may come from another app (SY omits some Mihon-required
        # fields); files we wrote (the second) must satisfy Mihon strictly
        missing = set() if index == 0 else None
        backup = parse(data, BACKUP, "Backup", unknown, missing)
        if missing:
            print(f"note {path}: fields Mihon requires are absent: {sorted(missing)}")
        mangas = backup.get("backupManga", [])
        chapters = sum(len(m.get("chapters", [])) for m in mangas)
        print(f"PASS {path}: {len(mangas)} manga, {chapters} chapters, unknown fields {sorted(unknown)}")
        states.append(chapter_state(backup))
    if len(states) == 2:
        assert states[0] == states[1], "chapter state differs between the two files"
        print(f"PASS chapter state identical ({len(states[0])} chapters)")


def main():
    if sys.argv[1] == "--generic":
        return generic(sys.argv[2:])
    fixture_path, export_path, native_path, expect_path = sys.argv[1:5]
    with open(expect_path) as fh:
        expect = json.load(fh)
    fixture, unknown = load(fixture_path)
    exp = expect["fixture"]
    mangas = fixture["backupManga"]
    assert len(mangas) == exp["manga"], "manga count"
    assert [m.get("title") for m in mangas] == exp["titles"], "titles"
    assert [str(s["sourceId"]) for s in fixture["backupSources"]] == exp["sources"], "64-bit source ids"
    chapters = sum(len(m.get("chapters", [])) for m in mangas)
    read = sum(1 for m in mangas for c in m.get("chapters", []) if c.get("read"))
    assert (chapters, read) == (exp["chapters"], exp["read"]), "chapter/read counts"
    assert ("Backup", 104) in unknown and ("Backup.backupManga", 800) in unknown, "preserved extras"
    # favorite absent means true in Mihon; the browsed entry must say false explicitly
    fav = {m["title"]: m.get("favorite", True) for m in mangas}
    assert fav["Dex Browsed"] is False and fav["Dex One"] is True
    print(f"PASS independent decode of fixture: {len(mangas)} manga, {chapters} chapters, {read} read")

    export, _ = load(export_path)
    assert len(export["backupManga"]) == expect["export"]["manga"]
    a, b = chapter_state(fixture), chapter_state(export)
    assert a == b, f"chapter state differs after Lua toLibrary/fromLibrary: {set(a.items()) ^ set(b.items())}"
    cats_f = {c["order"]: c["name"] for c in fixture["backupCategories"]}
    cats_e = {c["order"]: c["name"] for c in export["backupCategories"]}
    for mf in fixture["backupManga"]:
        me = next(m for m in export["backupManga"] if (m["source"], m["url"]) == (mf["source"], mf["url"]))
        assert sorted(cats_f[o] for o in mf.get("categories", [])) == \
            sorted(cats_e[o] for o in me.get("categories", [])), "category membership"
        hf = {(h["url"], h["lastRead"]) for h in mf.get("history", [])}
        he = {(h["url"], h["lastRead"]) for h in me.get("history", [])}
        assert hf == he, "history"
        tf = {(t["syncId"], t.get("mediaId", 0), t.get("status", 0)) for t in mf.get("tracking", [])}
        te = {(t["syncId"], t.get("mediaId", 0), t.get("status", 0)) for t in me.get("tracking", [])}
        assert tf == te, "tracking"
    print(f"PASS independent decode of export: {len(a)} chapter states identical to fixture")

    native, _ = load(native_path)
    dex = next(m for m in native["backupManga"] if m["source"] == 2499283573021220255)
    assert dex["url"].startswith("/manga/") and all(c["url"].startswith("/chapter/") for c in dex["chapters"])
    assert dex["dateAdded"] == 1764000000000 and dex["favorite"] is True
    print(f"PASS independent decode of native export: {len(native['backupManga'])} manga with Mihon urls")


if __name__ == "__main__":
    main()
