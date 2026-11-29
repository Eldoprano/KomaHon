#!/usr/bin/env python3
"""Update the connected N613 manga UI while preserving KOReader and user settings."""
from __future__ import annotations

import hashlib
import os
from pathlib import Path
import shutil
import sys
import time
import zipfile

ROOT = Path(__file__).resolve().parents[1]
ARCHIVE = ROOT / "dist/kobo-manga/kobo-manga-update.zip"
BACKUP = ROOT / "dist/kobo-manga/device-backup-2026-09-26-before-ui-update"
OLD_NAME = "Welcome to the N_H_K_-e5ba2335a9d88ef8"
OLD_CHAPTER = "Chapter 1-6a402c0762a854ec"


def digest(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def atomic(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    part = path.with_name(path.name + ".manga-update-part")
    with part.open("wb") as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())
    part.replace(path)


def main() -> None:
    assert len(sys.argv) == 3, "Usage: update_kobo_manga.py KOBOeReader SD_MOUNT"
    started = time.monotonic()
    mount, sd = (Path(value).resolve(strict=True) for value in sys.argv[1:])
    assert mount.name == "KOBOeReader" and sd.name == "1962-F628"
    version = (mount / ".kobo/version").read_text().split(",")
    assert version[0] == "613A372043780" and version[2].startswith("4.38.")
    assert (mount / ".adds/koreader/koreader.sh").is_file()
    assert (mount / ".adds/koreader/plugins/mangalibrary.koplugin/main.lua").is_file()
    assert (BACKUP / ".adds/koreader/settings/mangalibrary.lua").is_file()
    assert (BACKUP / ".kobo/KoboReader.sqlite").is_file()
    assert ARCHIVE.is_file()
    assert not (mount / ".kobo/KoboRoot.tgz").exists(), "Pending Kobo update"

    # The existing chapter was explicitly offered for removal and backed up.
    old_folder = sd / "Manga" / OLD_NAME
    old_file = old_folder / (OLD_CHAPTER + ".cbz")
    saved_file = BACKUP / "sd-manga" / old_file.name
    if old_file.exists():
        assert saved_file.is_file() and digest(old_file) == digest(saved_file), "Old CBZ backup mismatch"
        children = {item.name for item in old_folder.iterdir()}
        assert children <= {old_file.name, OLD_CHAPTER + ".sdr"}, "Unexpected files in old manga folder"

    with zipfile.ZipFile(ARCHIVE) as archive:
        assert archive.testzip() is None, "Update archive failed CRC check"
        files = [member for member in archive.infolist() if not member.is_dir()]
        for index, member in enumerate(files, 1):
            assert time.monotonic() - started < 300, "Update exceeded five-minute limit"
            path = Path(member.filename)
            assert not path.is_absolute() and ".." not in path.parts
            assert member.filename.startswith((".adds/koreader/plugins/mangalibrary.koplugin/", ".adds/nm/"))
            target = mount / path
            data = archive.read(member)
            if not target.exists() or hashlib.sha256(data).hexdigest() != digest(target):
                atomic(target, data)
            print(f"[update {index}/{len(files)}] {member.filename}", flush=True)

    # Only this laptop's public key is installed; passwordless SSH stays off.
    key = Path.home() / ".ssh/id_ed25519.pub"
    assert key.is_file() and key.read_text().startswith("ssh-ed25519 ")
    authorized = mount / ".adds/koreader/settings/SSH/authorized_keys"
    keys = authorized.read_text().splitlines() if authorized.exists() else []
    public_key = key.read_text().strip()
    if public_key not in keys:
        keys.append(public_key)
        atomic(authorized, ("\n".join(keys) + "\n").encode())
    settings = mount / ".adds/koreader/settings.reader.lua"
    current = settings.read_bytes()
    assert (BACKUP / ".adds/koreader/settings.reader.lua").is_file()
    assert current.startswith(b"-- ./settings.reader.lua\nreturn {\n")
    additions = []
    for name in ("SSH_key_only_auth",):
        token = ('["' + name + '"]').encode()
        if token not in current:
            additions.append(b"    " + token + b" = true,\n")
    if additions:
        current = current.replace(b"return {\n", b"return {\n" + b"".join(additions), 1)
        atomic(settings, current)
    print("[ssh] Public key installed; key-only SSH can be started manually in KOReader", flush=True)

    if old_file.exists():
        old_file.unlink()
        sidecar = old_folder / (OLD_CHAPTER + ".sdr")
        if sidecar.is_dir():
            saved_sidecar = BACKUP / "sd-manga" / sidecar.name
            assert saved_sidecar.is_dir(), "Old reading sidecar was not backed up"
            shutil.rmtree(sidecar)
        old_folder.rmdir()
        print("[cleanup] Removed backed-up legacy chapter for clean redownload", flush=True)
    os.sync()
    print(f"[done] Update completed in {time.monotonic()-started:.1f}s", flush=True)


if __name__ == "__main__":
    main()
