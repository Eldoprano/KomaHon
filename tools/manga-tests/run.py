#!/usr/bin/env python3
"""Bounded deterministic suite using an extracted official KOReader runtime."""
import os
from pathlib import Path
import re
import subprocess
import sys

repo = Path(__file__).resolve().parents[2]
runtime = Path(sys.argv[1]).resolve()
# The default Suwayomi server of the tests: never the real KomaHon server.
env = dict(os.environ, MANGA_REPO=str(repo), SDL_VIDEODRIVER="dummy",
           MANGA_LIBRARY_SUWAYOMI_URL="https://komahon.example.org")
for name in ("suwayomi", "anilist", "tokenfile", "trackers", "trackers_anilist", "trackers_mal", "trackers_kitsu", "trackers_mangaupdates", "trackers_optional", "trackers_relay", "tracker_login_ui", "libraryfile", "download_validation", "http", "grid", "queue", "reader", "reader_native", "reader_fitwidth", "reader_defaults", "keep_read_chapters", "koreaderaccess", "backup", "phonebackup", "backup_phone_ui", "backup_repos", "backup_extensions", "default_server", "removed_sources", "nsfw_hint_ui", "extension_repos_ui", "extension_search_getsource", "sync", "sync_restored", "configimport", "settings_file", "logreport", "ui", "navigation", "perf_back", "reader_flow", "sleepscreen", "storage_prune", "storage_write_fail", "async_guard", "storage_stale_library", "sync_apply", "trackers_queue", "storage_ui", "storage_full", "storage_cleanup_ui", "direct_images", "direct_covers", "chapter_order", "migrate_twins", "settings_layout", "readability", "online_check", "trackers_search", "library_tap", "update_skip", "migrate_flow", "memory", "library_memory", "stream_preview", "preload", "source_fix", "keep_awake", "wifi", "reader_scrollhint", "manga_description", "downloads_auto", "library_sort_covers", "feedback_fixes", "downloads_settings", "restore_flow", "need_network", "need_network_async", "wifi_dialogs", "nickelmenu", "custom_cover", "restore_syncyomi", "poweroff", "autocrop", "downloads_queue_ui", "launch"):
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
print("All deterministic checks passed", flush=True)
