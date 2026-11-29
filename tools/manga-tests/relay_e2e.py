#!/usr/bin/env python3
"""Phone login end to end against a local PocketBase. Not part of run.py.

    timeout 180 python3 tools/manga-tests/relay_e2e.py RUNTIME POCKETBASE BACKEND

RUNTIME     extracted KOReader runtime (~/Projects/koreader-refs/runtime/lib/koreader)
POCKETBASE  PocketBase 0.30 binary
BACKEND     komahon-backend checkout (its login/pb_hooks are used)

A temp PocketBase runs the relay hooks; this script plays a mock AniList /
MyAnimeList (authorize redirects straight back with a code, token endpoint
hands out fake tokens) and the phone (opens the QR URL and follows the
redirects). The device half is relay_e2e.lua in the KOReader runtime: the
plugin's real HTTP client, start, polling rounds, pickup, tracker login.
"""
import json, os, pathlib, shutil, subprocess, sys, tempfile, threading, time, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

runtime, PB, backend = (pathlib.Path(a).resolve() for a in sys.argv[1:4])
repo = pathlib.Path(__file__).resolve().parents[2]
root = pathlib.Path(tempfile.mkdtemp(prefix="komahon-relay-e2e-"))
hooks = root / "hooks"
hooks.mkdir()
for f in (backend / "login" / "pb_hooks").glob("*.js"):
    shutil.copy2(f, hooks / f.name)
PORT, MOCK = 18097, 18098
base = f"http://127.0.0.1:{PORT}"
mock = f"http://127.0.0.1:{MOCK}"
(root / "komahon-login.json").write_text(json.dumps({
    "public_url": base,
    "anilist": {"client_id": "4242", "client_secret": "e2e-secret",
                "authorize_url": mock + "/anilist/authorize", "token_url": mock + "/anilist/token"},
    "mal": {"client_id": "0123456789abcdef0123456789abcdef",
            "authorize_url": mock + "/mal/authorize", "token_url": mock + "/mal/token"},
}))
passed = []


def check(ok, name):
    assert ok, name
    passed.append(name)
    print("PASS", name, flush=True)


class Mock(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):  # authorize: the user "logs in" at once
        q = dict(urllib.parse.parse_qsl(urllib.parse.urlparse(self.path).query))
        target = q["redirect_uri"] + "?" + urllib.parse.urlencode({"code": "e2e-code-" + q["state"][:6], "state": q["state"]})
        self.send_response(302)
        self.send_header("Location", target)
        self.end_headers()

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
        prov = "anilist" if self.path.startswith("/anilist") else "mal"
        resp = {"token_type": "Bearer", "expires_in": 3600, "access_token": f"{prov}-access-token-" + "x" * 40}
        if prov == "mal":
            resp["refresh_token"] = "mal-refresh-token-" + "y" * 40
        raw = json.dumps(resp).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)


mock_server = ThreadingHTTPServer(("127.0.0.1", MOCK), Mock)
threading.Thread(target=mock_server.serve_forever, daemon=True).start()
log = open(root / "server.log", "w")
pb = subprocess.Popen([PB, "serve", f"--http=127.0.0.1:{PORT}", "--dir=" + str(root / "data"), "--hooksDir=" + str(hooks),
                       "--migrationsDir=" + str(root / "migrations"), "--publicDir=" + str(root / "public")], stdout=log, stderr=log)
try:
    for _ in range(100):
        try:
            urllib.request.urlopen(base + "/api/health", timeout=2)
            break
        except Exception:
            time.sleep(0.1)
    for provider in ("anilist", "mal"):
        t0 = time.time()
        env = dict(os.environ, MANGA_REPO=str(repo), SDL_VIDEODRIVER="dummy", RELAY_PROVIDER=provider,
                   MANGA_LIBRARY_LOGIN_URL=base + "/api/komahon/login")
        dev = subprocess.Popen([str(runtime / "luajit"), "-lsetupkoenv", str(repo / "tools/manga-tests/relay_e2e.lua"), str(repo)],
                               cwd=runtime, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        lines, creds, after = [], None, None
        for line in dev.stdout:
            line = line.rstrip("\n")
            if line.startswith(("QR ", "CODE ", "[round", "CREDS ", "AFTER ")) or "rror" in line:
                print(f"  device[{provider}] {line[:160]}", flush=True)
            lines.append(line)
            if line.startswith("QR "):
                qr = line[3:]
                check(qr.startswith(base + "/api/komahon/login/"), f"{provider}: device shows the QR URL")
            if line.startswith("[round 1] pending"):  # one round of polling went by: now the phone
                with urllib.request.urlopen(qr, timeout=30) as resp:  # the phone: relay -> provider -> callback
                    page = resp.read().decode()
                check("Done!" in page, f"{provider}: phone ends on the done page")
            if line.startswith("CREDS "):
                creds = json.loads(line[6:])
            if line.startswith("AFTER "):
                after = line[6:]
        dev.wait(timeout=60)
        check(dev.returncode == 0, f"{provider}: device run ok")
        check(any("pending opened=false" in l for l in lines), f"{provider}: device saw pending before the phone")
        if provider == "anilist":
            check(creds and creds["username"] == "e2e-reader" and creds["token"] == "len61" and creds["via_relay"],
                  "anilist: device stored the login")
        else:
            check(creds and creds["username"] == "e2e-mal" and creds["refresh_token"] == "len58"
                  and creds["client_id"] == "0123456789abcdef0123456789abcdef", "mal: device stored tokens and client id")
        check(after == "expired", f"{provider}: session gone after pickup")
        check(time.time() - t0 < 30, f"{provider}: login done within {time.time() - t0:.0f} s")
    text = (root / "server.log").read_text()
    check("access-token" not in text and "e2e-code" not in text, "server output has no token or code")
    print(f"ALL {len(passed)} E2E CHECKS PASSED", flush=True)
finally:
    pb.terminate()
    mock_server.shutdown()
    shutil.rmtree(root, ignore_errors=True)
