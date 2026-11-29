#!/usr/bin/env python3
"""Build the source/plugin and first-install Kobo archives from local releases."""
import hashlib
import json
from pathlib import Path
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "dist/kobo-manga"
PLUGIN = ROOT / "plugins/mangalibrary.koplugin"
OFFICIAL = OUT / "koreader-kobo-v2026.07.1.zip"
NICKEL = OUT / "KoboRoot.tgz"


def revision():
    """What git archive would write into revision.txt (export-subst), plus a dirty mark."""
    rev = subprocess.run(["git", "-C", str(ROOT), "log", "-1", "--format=%h %cs"],
                         capture_output=True, text=True, check=True).stdout.strip()
    dirty = subprocess.run(["git", "-C", str(ROOT), "status", "--porcelain", "--", str(PLUGIN)],
                           capture_output=True, text=True, check=True).stdout.strip()
    return rev + (" +changes" if dirty else "") + "\n"


def write_plugin_file(dst, file, name, rev):
    if file == PLUGIN / "revision.txt":
        dst.writestr(name, rev)
    else:
        dst.write(file, name)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    assert OFFICIAL.is_file() and NICKEL.is_file(), "Download official releases first"
    plugin_files = sorted(p for p in PLUGIN.rglob("*") if p.is_file())
    rev = revision()
    with zipfile.ZipFile(OUT / "mangalibrary-plugin.zip", "w", zipfile.ZIP_DEFLATED) as dst:
        for file in plugin_files:
            write_plugin_file(dst, file, "mangalibrary.koplugin/" + file.relative_to(PLUGIN).as_posix(), rev)
    print(f"[1/3] Packaged {len(plugin_files)} plugin files", flush=True)
    with zipfile.ZipFile(OUT / "kobo-manga-update.zip.part", "w", zipfile.ZIP_DEFLATED) as dst:
        for file in plugin_files:
            write_plugin_file(dst, file, ".adds/koreader/plugins/mangalibrary.koplugin/" + file.relative_to(PLUGIN).as_posix(), rev)
        dst.write(PLUGIN / "kobo" / "nickelmenu", ".adds/nm/manga-library")
    (OUT / "kobo-manga-update.zip.part").replace(OUT / "kobo-manga-update.zip")
    bundle = OUT / "kobo-glo-manga-install.zip"
    with zipfile.ZipFile(OFFICIAL) as src, zipfile.ZipFile(
        str(bundle) + ".part", "w", zipfile.ZIP_DEFLATED
    ) as dst:
        entries = src.infolist()
        for i, entry in enumerate(entries, 1):
            path = Path(entry.filename)
            assert not path.is_absolute() and ".." not in path.parts
            assert entry.filename.startswith("koreader/") or entry.filename == "koreader.png"
            # Preserve executable modes from the official package.
            entry.filename = ".adds/" + entry.filename
            with src.open(path.as_posix()) as inp, dst.open(entry, "w") as target:
                while block := inp.read(65536):
                    target.write(block)
            if i % 500 == 0 or i == len(entries):
                print(f"[2/3] Official KOReader files {i}/{len(entries)}", flush=True)
        for file in plugin_files:
            write_plugin_file(dst, file, ".adds/koreader/plugins/mangalibrary.koplugin/" + file.relative_to(PLUGIN).as_posix(), rev)
        dst.write(PLUGIN / "kobo" / "nickelmenu", ".adds/nm/manga-library")
        dst.write(NICKEL, ".kobo/KoboRoot.tgz")
        # No separate KOReader entry: KomaHon's entry starts KOReader, and
        # its file browser is under More, so the menu has one obvious choice.
    Path(str(bundle) + ".part").replace(bundle)
    artifacts = [OFFICIAL, NICKEL, OUT / "mangalibrary-plugin.zip", OUT / "kobo-manga-update.zip", bundle]
    with (OUT / "SHA256SUMS").open("w") as stream:
        for file in artifacts:
            digest = hashlib.file_digest(file.open("rb"), "sha256").hexdigest()
            stream.write(f"{digest}  {file.name}\n")
    manifest = {
        "koreader": "https://github.com/koreader/koreader/releases/tag/v2026.07.1",
        "nickelmenu": "https://github.com/pgaskin/NickelMenu/releases/tag/v0.6.0",
        "target": "Kobo Glo N613, original Kobo firmware 4.x, not Kobo 5.x",
        "plugin": "experimental; local validation does not substitute for Kobo hardware testing",
    }
    (OUT / "PROVENANCE.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"[3/3] {bundle.name}: {bundle.stat().st_size / 1024**2:.1f} MiB", flush=True)


if __name__ == "__main__":
    main()
