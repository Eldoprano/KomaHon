"""Verify archives from download.lua with Python's independent ZIP implementation."""
import pathlib
import sys
import zipfile

root = pathlib.Path(sys.argv[1])
archives = list(root.rglob("*.cbz"))
assert len(archives) == 5, archives
for path in archives:
    with zipfile.ZipFile(path) as archive:
        assert archive.namelist() in (["0001.png", "0002.png"], ["0001.png"])
        assert archive.testzip() is None
        assert archive.read("0001.png").startswith(b"\x89PNG\r\n\x1a\n")
    print(f"PASS independent ZIP/CRC verification: {path.name}", flush=True)
assert not list(root.rglob("*.cbz.part"))
