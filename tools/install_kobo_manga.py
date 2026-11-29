#!/usr/bin/env python3
"""Install the reviewed Kobo archive on a mounted N613, preserving user data.

Progress is streamed; each archive member is committed via a same-volume rename.
Rerunning after an interruption verifies and skips completed members. The Kobo
update trigger is written only after every other file and configuration check.
"""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import sys
import time
import zipfile

ROOT = Path(__file__).resolve().parents[1]
ARCHIVE = ROOT / "dist/kobo-manga/kobo-glo-manga-install.zip"
BACKUP = ROOT / "dist/kobo-manga/device-backup-2026-09-26"
EXPECTED_MODEL = "613A372043780"
EXCLUSION = b"ExcludeSyncFolders=(\\\\.(?!kobo|adobe).+|([^.][^/]*/)+\\\\..+)"
LIMIT_SECONDS = 15 * 60


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def file_sha(path: Path) -> str:
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def write_atomic(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    part = path.with_name(path.name + ".manga-install-part")
    with part.open("wb") as handle:
        handle.write(data)
        handle.flush()
        os.fsync(handle.fileno())
    part.replace(path)


def main() -> None:
    assert len(sys.argv) == 2, "Usage: install_kobo_manga.py /media/user/KOBOeReader"
    mount = Path(sys.argv[1]).resolve(strict=True)
    assert mount.name == "KOBOeReader", "Target is not the mounted Kobo internal volume"
    assert os.access(mount, os.W_OK), "The Kobo mount is not writable"
    version = (mount / ".kobo/version").read_text().strip().split(",")
    assert version[0] == EXPECTED_MODEL, "Connected device is not the inspected Kobo Glo N613"
    assert version[2].startswith("4.38."), "Firmware changed since inspection; review before installing"
    assert not (mount / ".adds/koreader").exists() or (mount / ".adds/koreader/plugins/mangalibrary.koplugin").exists(), \
        "An unrecognised KOReader installation exists; stop to preserve it"
    trigger = mount / ".kobo/KoboRoot.tgz"
    assert not trigger.exists(), "A Kobo update is already pending"
    config = mount / ".kobo/Kobo/Kobo eReader.conf"
    original = config.read_bytes()
    assert sha((BACKUP / "Kobo eReader.conf").read_bytes()) in (sha(original), "1ef2b7012423ba30cee211dcb45eb90d36f5a70c883f43d576d0a9d826114ed8"), \
        "No verified pre-install configuration backup"
    lines = original.splitlines()
    existing = [line for line in lines if line.startswith(b"ExcludeSyncFolders=")]
    assert not existing or existing == [EXCLUSION], "Existing folder exclusions need manual merging"
    if not existing:
        ending = b"\r\n" if b"\r\n" in original else b"\n"
        assert b"[FeatureSettings]" not in lines, "Existing FeatureSettings section needs review"
        modified = original.rstrip(b"\r\n") + ending + ending + b"[FeatureSettings]" + ending + EXCLUSION + ending
        write_atomic(config, modified)
        print("[setup] Preserved Kobo settings and added KOReader folder exclusion", flush=True)
    else:
        print("[setup] KOReader folder exclusion already present", flush=True)

    settings = mount / ".adds/koreader/settings/mangalibrary.lua"
    if not settings.exists():
        write_atomic(settings, b'return { ["download_dir"] = "/mnt/sd/Manga", ["library"] = {} }\n')
        print("[setup] Manga downloads configured for the inserted SD card", flush=True)

    begun = time.monotonic()
    installed = skipped = 0
    with zipfile.ZipFile(ARCHIVE) as archive:
        members = archive.infolist()
        assert archive.testzip() is None, "Install archive CRC check failed"
        print(f"[setup] Verified {len(members)} archive members", flush=True)
        for index, info in enumerate(members, 1):
            assert time.monotonic() - begun < LIMIT_SECONDS, "Installation exceeded 15-minute cap; rerun to resume"
            name = info.filename
            parts = Path(name).parts
            assert name.startswith((".adds/", ".kobo/")) and ".." not in parts and not Path(name).is_absolute(), \
                "Unsafe archive path"
            if name == ".kobo/KoboRoot.tgz":
                continue
            dest = mount / name
            if info.is_dir():
                dest.mkdir(parents=True, exist_ok=True)
                continue
            data = archive.read(info)
            if dest.exists():
                assert dest.is_file() and file_sha(dest) == sha(data), f"Existing file differs: {name}"
                skipped += 1
            else:
                write_atomic(dest, data)
                installed += 1
            if index % 50 == 0 or index == len(members):
                print(f"[{index}/{len(members)}] Copied {installed}, verified existing {skipped}; {time.monotonic()-begun:.0f}s", flush=True)
                (BACKUP / "install-progress.json").write_text(json.dumps({
                    "member": index, "total": len(members), "copied": installed, "verified_existing": skipped,
                    "seconds": round(time.monotonic()-begun), "trigger_written": False,
                }, indent=2) + "\n")
        assert (mount / ".adds/koreader/koreader.sh").is_file()
        assert (mount / ".adds/nm/koreader").is_file()
        assert (mount / ".adds/koreader/plugins/mangalibrary.koplugin/main.lua").is_file()
        os.sync()
        data = archive.read(".kobo/KoboRoot.tgz")
        write_atomic(trigger, data)
        assert file_sha(trigger) == sha(data), "Kobo update trigger verification failed"
        os.sync()
    (BACKUP / "install-progress.json").write_text(json.dumps({
        "member": len(members), "total": len(members), "copied": installed,
        "verified_existing": skipped, "seconds": round(time.monotonic()-begun),
        "trigger_written": True,
    }, indent=2) + "\n")
    print(f"[done] KOReader and Manga Library installed; {installed} files copied in {time.monotonic()-begun:.0f}s", flush=True)


if __name__ == "__main__":
    main()
