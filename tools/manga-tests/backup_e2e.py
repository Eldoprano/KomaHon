#!/usr/bin/env python3
"""Restore from your phone end to end against a local PocketBase. Not part of run.py.

    timeout 300 uv run --with cryptography python3 tools/manga-tests/backup_e2e.py RUNTIME POCKETBASE BACKEND

RUNTIME     extracted KOReader runtime (~/Projects/koreader-refs/runtime/lib/koreader)
POCKETBASE  PocketBase 0.30 binary
BACKEND     komahon-backend checkout (its backup/pb_hooks are used)

A temp PocketBase runs the backup drop hooks. This script plays the phone:
it opens the QR URL (without the #k= part, as a browser would), encrypts a
Mihon-style backup with AES-256-GCM (Python's cryptography, independent of
the e-reader's libcrypto and of the page's WebCrypto) and uploads it. The
device half is backup_e2e.lua: the plugin's real HTTP client, start,
polling rounds, download, decryption, delete.
With --wait-browser the script does not upload: open the printed URL in a
browser and upload a .tachibk there (checks the page's own WebCrypto code).
"""
import base64, gzip, hashlib, json, os, pathlib, shutil, subprocess, sys, tempfile, time, urllib.parse, urllib.request

runtime, PB, backend = (pathlib.Path(a).resolve() for a in sys.argv[1:4])
browser = "--wait-browser" in sys.argv
repo = pathlib.Path(__file__).resolve().parents[2]
root = pathlib.Path(tempfile.mkdtemp(prefix="komahon-backup-e2e-"))
hooks, drop = root / "hooks", root / "drop"
hooks.mkdir()
for f in (backend / "backup" / "pb_hooks").glob("*.js"):
    shutil.copy2(f, hooks / f.name)
PORT = 18098
base = f"http://127.0.0.1:{PORT}"
(root / "komahon-login.json").write_text(json.dumps({"public_url": base}))
checks = []


def check(ok, name):
    assert ok, name
    checks.append(name)
    print("PASS", name, flush=True)


def phone_upload(qr):
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    url, _, frag = qr.partition("#")
    key = base64.urlsafe_b64decode(urllib.parse.parse_qs(frag)["k"][0] + "=")
    with urllib.request.urlopen(url, timeout=30) as resp:  # the browser never sends the fragment
        page = resp.read().decode()
    code = page.split('data-code="')[1].split('"')[0]
    iv = os.urandom(12)
    ct = AESGCM(key).encrypt(iv, PLAIN, b"komahon-backup:" + code.encode())
    body = f"KHB1:{base64.b64encode(iv).decode()}:{base64.b64encode(ct).decode()}".encode()
    r = urllib.request.Request(url, data=body, headers={"Content-Type": "text/plain"}, method="POST")
    with urllib.request.urlopen(r, timeout=60) as resp:
        return resp.status, body


PLAIN = gzip.compress(os.urandom(300_000) + b"mihon backup stand-in")
log = open(root / "server.log", "w")
pb = subprocess.Popen([PB, "serve", f"--http=127.0.0.1:{PORT}", "--dir=" + str(root / "data"), "--hooksDir=" + str(hooks),
                       "--migrationsDir=" + str(root / "migrations"), "--publicDir=" + str(root / "public")],
                      stdout=log, stderr=log, env=dict(os.environ, KOMAHON_BACKUP_DIR=str(drop)))
try:
    for _ in range(100):
        try:
            urllib.request.urlopen(base + "/api/health", timeout=2)
            break
        except Exception:
            time.sleep(0.1)
    out = root / "from_phone.tachibk"
    env = dict(os.environ, MANGA_REPO=str(repo), SDL_VIDEODRIVER="dummy",
               MANGA_LIBRARY_BACKUP_URL=base + "/api/komahon/backup", BACKUP_OUT=str(out))
    dev = subprocess.Popen([str(runtime / "luajit"), "-lsetupkoenv", str(repo / "tools/manga-tests/backup_e2e.lua"), str(repo)],
                           cwd=runtime, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    saved = after = None
    sent = b""
    for line in dev.stdout:
        line = line.rstrip("\n")
        if line.startswith(("QR ", "[round", "SAVED ", "AFTER ")) or "rror" in line:
            print("  device", line[:200], flush=True)
        if line.startswith("QR "):
            qr = line[3:]
            check(qr.startswith(base + "/api/komahon/backup/") and "#k=" in qr, "device shows the QR URL with the key")
            if browser:
                print("OPEN IN A BROWSER:", qr, flush=True)
        if line.startswith("[round 1]") and not browser:
            status, sent = phone_upload(qr)
            check(status == 200, "phone uploaded the encrypted backup")
            stored = list(drop.glob("*.khb"))
            check(len(stored) == 1 and PLAIN[:64] not in stored[0].read_bytes()
                  and qr.split("#k=")[1].encode() not in stored[0].read_bytes(), "server holds ciphertext only, no key")
        if line.startswith("SAVED "):
            saved = line[6:]
        if line.startswith("AFTER "):
            after = line[6:]
    dev.wait(timeout=60)
    check(dev.returncode == 0, "device run ok")
    got = pathlib.Path(saved).read_bytes()
    if browser:
        check(got[:2] == b"\x1f\x8b", f"device decrypted the browser's upload (sha256 {hashlib.sha256(got).hexdigest()[:16]})")
    else:
        check(got == PLAIN, "device decrypted exactly the phone's file")
    check(after == "expired" and list(drop.glob("*")) == [], "server deleted the upload after the device fetched it")
    blob = (root / "server.log").read_text()
    check(not sent or sent[40:120].decode() not in blob, "upload content not in the server log")
    print(f"ALL {len(checks)} CHECKS PASSED", flush=True)
finally:
    pb.terminate()
    shutil.rmtree(root, ignore_errors=True)
