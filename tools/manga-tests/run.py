#!/usr/bin/env python3
"""Bounded deterministic suite using an extracted official KOReader runtime."""
import os
from pathlib import Path
import re
import subprocess
import sys
import zipfile

repo = Path(__file__).resolve().parents[2]
runtime = Path(sys.argv[1]).resolve()
env = dict(os.environ, MANGA_REPO=str(repo), SDL_VIDEODRIVER="dummy")
for name in ("sources", "catalog", "suwayomi", "anilist", "tokenfile", "trackers", "trackers_anilist", "trackers_mal", "trackers_kitsu", "trackers_mangaupdates", "trackers_optional", "libraryfile", "download_validation", "volume", "volume_queue", "http", "grid", "queue", "reader", "reader_native", "koreaderaccess", "backup", "sync", "configimport", "logreport", "extension_repo", "ui", "storage_prune", "launch"):
    print(f"[tests] {name}", flush=True)
    # Each subprocess has its own module cache; HTTP mocks cannot leak into UI.
    script = repo / f"tools/manga-tests/{name}.lua"
    case_env = dict(env, MANGA_LIBRARY_START="1") if name == "launch" else env
    result = subprocess.run(
        [str(runtime / "luajit"), "-lsetupkoenv", str(script), str(repo)],
        cwd=runtime, env=case_env, timeout=45, text=True, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    print(result.stdout, end="", flush=True)
    result.check_returncode()
    if name == "download_validation":
        match = re.search(r"ZIP_MANIFEST=(.+)", result.stdout)
        assert match, "Missing archive manifest"
        subprocess.run([sys.executable, str(repo / "tools/manga-tests/download_zip.py"),
                        str(Path(match[1]).parent)], check=True, timeout=15)
    if name == "backup":
        found = {k: re.search(rf"BACKUP_{k}=(.+)", result.stdout) for k in ("FIXTURE", "EXPORT", "NATIVE", "EXPECT")}
        assert all(found.values()), "Missing backup fixture paths"
        # Independent pure-Python protobuf decoder with Mihon's field numbers.
        subprocess.run([sys.executable, str(repo / "tools/manga-tests/backup_check.py")]
                       + [found[k][1] for k in ("FIXTURE", "EXPORT", "NATIVE", "EXPECT")],
                       check=True, timeout=30)
        real = re.search(r"BACKUP_REAL=(.+)\|(.+)", result.stdout)
        if real:
            subprocess.run([sys.executable, str(repo / "tools/manga-tests/backup_check.py"), "--generic",
                            real[1], real[2]], check=True, timeout=60)
    if name == "volume":
        match = re.search(r"VOLUME_MANIFEST=(.+)", result.stdout)
        assert match, "Missing volume archive manifest"
        archives = sorted(Path(match[1]).rglob("Volume *.cbz"))
        assert len(archives) == 4, "Expected four generated sample volumes"
        for archive in archives:
            with zipfile.ZipFile(archive) as handle:
                assert handle.testzip() is None, f"Corrupt volume: {archive}"
                assert handle.namelist(), f"Empty volume: {archive}"
            print(f"PASS independent volume ZIP/CRC verification: {archive.name}", flush=True)
    if name == "volume_queue":
        match = re.search(r"VOLUME_QUEUE_MANIFEST=(.+)", result.stdout)
        assert match, "Missing queued volume manifest"
        archives = sorted(Path(match[1]).rglob("Volume *.cbz"))
        assert len(archives) == 2, "Expected two queued sample volumes"
        for archive in archives:
            with zipfile.ZipFile(archive) as handle:
                assert handle.testzip() is None, f"Corrupt queued volume: {archive}"
                assert len(handle.namelist()) == 2, f"Unexpected chapter pages: {archive}"
            print(f"PASS independent queued volume ZIP/CRC verification: {archive.name}", flush=True)
print("All deterministic checks passed", flush=True)
