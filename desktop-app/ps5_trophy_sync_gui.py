#!/usr/bin/env python3
"""Cross-platform PS5 Trophy Sync Desktop GUI (Windows / Linux / macOS).

Runs a self-contained localhost Web UI and opens the user's default browser.
Works from source with Python 3.9+ standard library or packaged via PyInstaller.
"""

from __future__ import annotations

import argparse
import hashlib
import http.server
import json
import os
import struct
import sys
import threading
import urllib.parse
import webbrowser
from pathlib import Path
from typing import Any, Dict, List, Optional

# Support both source execution and PyInstaller frozen bundle
if getattr(sys, "frozen", False) and hasattr(sys, "_MEIPASS"):
    sys.path.insert(0, str(Path(sys._MEIPASS) / "tools"))
else:
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import psn_sync_cli  # noqa: E402


def parse_trptitle_dat_summary(buf: bytes) -> Dict[str, Any]:
    """Read-only parser for PS5 T2PD v1 TRPTITLE.DAT files."""
    if len(buf) < 1120 or len(buf) > 1024 * 1024:
        raise ValueError("TRPTITLE.DAT size out of bounds")
    if buf[:4] != b"T2PD" or struct.unpack(">I", buf[4:8])[0] != 0x10000:
        raise ValueError("Not a T2PD v1 TRPTITLE.DAT file")
    stride = struct.unpack(">Q", buf[8:16])[0]
    blocks = struct.unpack(">Q", buf[32:40])[0]
    if stride != 1056 or (len(buf) - 64) != blocks * 1056:
        raise ValueError("Invalid T2PD block layout")

    logical = bytearray(blocks * 1024)
    for i in range(blocks):
        blk = buf[64 + i * 1056 : 64 + (i + 1) * 1056]
        data, stored_hash = blk[:1024], blk[1024:1056]
        if hashlib.sha256(data).digest() != stored_hash:
            if any(b != 0 for b in blk):
                raise ValueError(f"SHA-256 mismatch in T2PD block {i}")
        logical[i * 1024 : (i + 1) * 1024] = data

    if logical[:4] != b"T2TD" or struct.unpack(">I", logical[4:8])[0] != 0x10000:
        raise ValueError("Unsupported T2TD header")

    state_count, state_off = 0, 0
    for i in range(9):
        p = 0x30 + i * 32
        btype, bsize, _, bcount, boff = struct.unpack(">IIIIQ", logical[p : p + 24])
        if btype == 0x800 and bsize == 80 and boff + bcount * 96 <= len(logical):
            state_count, state_off = bcount, boff
            break
    if state_count == 0:
        raise ValueError("Missing 0x800 trophy progress section")

    npwr = bytes(logical[0x260:0x26C]).decode("ascii", errors="replace")
    acct_hex = buf[0x200:0x208].hex()
    uid_hex = buf[0x208:0x20C].hex()

    earned = 0
    trophies: List[Dict[str, Any]] = []
    epoch_offset_us = 62135596800000000
    for i in range(state_count):
        p = state_off + i * 96
        tid, flags = struct.unpack(">II", logical[p + 16 : p + 24])
        ticks = struct.unpack(">Q", logical[p + 32 : p + 40])[0]
        is_earned = (flags & 1) != 0
        if is_earned:
            earned += 1
        unlocked_at = ""
        if is_earned and ticks >= epoch_offset_us:
            import datetime as dt

            sec = (ticks - epoch_offset_us) / 1_000_000.0
            unlocked_at = dt.datetime.fromtimestamp(sec, tz=dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        trophies.append({"id": tid, "earned": is_earned, "unlockedAt": unlocked_at})

    return {
        "npwr": npwr,
        "accountHex": acct_hex,
        "uid": uid_hex,
        "total": state_count,
        "earned": earned,
        "trophies": trophies,
    }


GUI_HTML = r"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>PS5 Trophy Sync — Windows / Linux / macOS</title>
<style>
  :root {
    --bg: #0b101b; --panel: #131c2e; --panel2: #182338; --border: #263552;
    --text: #eef3fb; --muted: #93a4c3; --accent: #3b82f6; --good: #10b981; --warn: #f59e0b;
  }
  * { box-sizing: border-box; }
  body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
         background: radial-gradient(circle at top right, #162442 0%, var(--bg) 60%); color: var(--text); }
  .wrap { max-width: 1080px; margin: 0 auto; padding: 20px; }
  header { display: flex; justify-content: space-between; align-items: center; gap: 12px; flex-wrap: wrap;
           padding-bottom: 14px; border-bottom: 1px solid var(--border); margin-bottom: 18px; }
  h1 { margin: 0; font-size: 22px; }
  .sub { font-size: 13px; color: var(--muted); }
  .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(320px, 1fr)); gap: 14px; }
  .card { background: var(--panel); border: 1px solid var(--border); border-radius: 14px; padding: 16px; }
  .card h2 { margin: 0 0 8px; font-size: 15px; }
  .card p { margin: 0 0 10px; font-size: 12px; color: var(--muted); }
  input, button { background: var(--panel2); color: var(--text); border: 1px solid var(--border);
                  border-radius: 8px; padding: 8px 11px; font-size: 13px; outline: none; }
  input { width: 100%; margin-bottom: 8px; }
  button { cursor: pointer; font-weight: 600; }
  button.primary { background: var(--accent); border-color: #60a5fa; color: #fff; }
  button:disabled { opacity: 0.55; cursor: not-allowed; }
  .row { display: flex; gap: 8px; flex-wrap: wrap; align-items: center; }
  .status { margin-top: 10px; font-size: 12px; padding: 8px 10px; border-radius: 8px;
            background: #0d1424; border: 1px solid var(--border); white-space: pre-wrap; }
  .stats { display: flex; gap: 10px; flex-wrap: wrap; margin-top: 10px; }
  .pill { background: #0f172a; border: 1px solid var(--border); border-radius: 8px; padding: 6px 10px; font-size: 12px; }
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div>
      <h1>PS5 Trophy Sync (Cross-Platform)</h1>
      <div class="sub">Windows · Linux · macOS companion for PS5 Trophy Viewer (FW 12.40)</div>
    </div>
    <button onclick="shutdownApp()">Quit App</button>
  </header>

  <div class="grid">
    <div class="card">
      <h2>1. Export PSN Trophies (English + Icons)</h2>
      <p>Sign into Sony at <code>ca.account.sony.com/api/v1/ssocookie</code>, paste your <code>npsso</code> (or an alt account's NPSSO + a public Target Online ID), and fetch all PS5/PS4/PS3/Vita titles in <code>en-US</code>.</p>
      <input type="text" id="onlineId" placeholder="Target Online ID (optional, blank = NPSSO owner)" />
      <input type="password" id="npsso" placeholder="64-char NPSSO or {'npsso':'...'}" />
      <div class="row">
        <button class="primary" id="exportBtn" onclick="runExport()">Fetch PSN Library</button>
        <button id="downloadBtn" onclick="downloadJson()" disabled>Save JSON File</button>
      </div>
      <div class="stats" id="psnStats" style="display:none;"></div>
      <div class="status" id="psnStatus">Idle — ready to export PSN library or load a JSON.</div>
    </div>

    <div class="card">
      <h2>2. Send Payload &amp; Sync to PS5</h2>
      <p>Stream <code>ps5-trophy-viewer.elf</code> to <code>elfldr</code> (port 9021), upload your PSN JSON to port 5912, and cache cover icons onto the PS5 for offline viewing.</p>
      <input type="text" id="ps5Ip" placeholder="PS5 IP address (e.g. 192.168.1.50)" />
      <div class="row" style="margin-bottom:8px;">
        <button class="primary" onclick="uploadToPs5()">Upload PSN JSON to PS5</button>
        <button onclick="cacheIcons()">Cache Icons on PS5</button>
      </div>
      <input type="file" id="elfFile" accept=".elf" />
      <button onclick="sendElf()">Send .elf to elfldr (:9021)</button>
      <div class="status" id="ps5Status">Waiting for PS5 IP...</div>
    </div>

    <div class="card">
      <h2>3. Inspect Local TRPTITLE.DAT (Read-Only)</h2>
      <p>Verify any backed-up PS5 <code>TRPTITLE.DAT</code> SHA-256 block hashes, owner Account Hex, UID, and unlock timestamps locally.</p>
      <input type="file" id="datFile" accept=".dat,.DAT" />
      <button onclick="inspectDat()">Inspect TRPTITLE.DAT</button>
      <div class="status" id="datStatus">Choose a TRPTITLE.DAT backup to inspect.</div>
    </div>
  </div>
</div>

<script>
let pollId = null;

async function api(url, opts) {
  const r = await fetch(url, opts);
  return r.json();
}

async function refreshState() {
  const s = await api('/api/state');
  document.getElementById('exportBtn').disabled = !!s.busy;
  document.getElementById('downloadBtn').disabled = !s.hasLibrary;
  document.getElementById('psnStatus').textContent = s.status || 'Idle';
  if (s.summary) {
    const st = document.getElementById('psnStats');
    st.style.display = 'flex';
    st.innerHTML = `<span class="pill">User: <b>${s.summary.onlineId || s.summary.accountHex}</b></span>` +
                   `<span class="pill">Titles: <b>${s.summary.titles}</b></span>` +
                   `<span class="pill">Earned: <b>${s.summary.earned}</b></span>`;
  }
  if (s.busy && !pollId) {
    pollId = setInterval(async () => {
      await refreshState();
      const cur = await api('/api/state');
      if (!cur.busy) { clearInterval(pollId); pollId = null; }
    }, 800);
  }
}

async function runExport() {
  const npsso = document.getElementById('npsso').value.trim();
  const onlineId = document.getElementById('onlineId').value.trim();
  const r = await api('/api/export', {
    method: 'POST', headers: {'Content-Type': 'application/json'},
    body: JSON.stringify({ npsso, onlineId })
  });
  if (r.error) document.getElementById('psnStatus').textContent = 'Error: ' + r.error;
  await refreshState();
}

function downloadJson() { window.location.href = '/api/download'; }

async function uploadToPs5() {
  const host = document.getElementById('ps5Ip').value.trim();
  document.getElementById('ps5Status').textContent = 'Uploading JSON to PS5...';
  const r = await api('/api/ps5/upload', {
    method: 'POST', headers: {'Content-Type': 'application/json'},
    body: JSON.stringify({ host })
  });
  document.getElementById('ps5Status').textContent = r.error ? ('Error: ' + r.error) : r.message;
}

async function cacheIcons() {
  const host = document.getElementById('ps5Ip').value.trim();
  document.getElementById('ps5Status').textContent = 'Caching Sony CDN cover icons onto PS5...';
  const r = await api('/api/ps5/cache-icons', {
    method: 'POST', headers: {'Content-Type': 'application/json'},
    body: JSON.stringify({ host })
  });
  document.getElementById('ps5Status').textContent = r.error ? ('Error: ' + r.error) : r.message;
}

async function sendElf() {
  const host = document.getElementById('ps5Ip').value.trim();
  const inp = document.getElementById('elfFile');
  if (!host) return alert('Enter PS5 IP first.');
  if (!inp.files || !inp.files.length) return alert('Choose ps5-trophy-viewer.elf first.');
  const buf = await inp.files[0].arrayBuffer();
  document.getElementById('ps5Status').textContent = 'Streaming ELF to port 9021...';
  const r = await fetch('/api/ps5/send-elf?host=' + encodeURIComponent(host), { method: 'POST', body: buf });
  const j = await r.json();
  document.getElementById('ps5Status').textContent = j.error ? ('Error: ' + j.error) : j.message;
}

async function inspectDat() {
  const inp = document.getElementById('datFile');
  if (!inp.files || !inp.files.length) return alert('Choose a TRPTITLE.DAT file.');
  const buf = await inp.files[0].arrayBuffer();
  const r = await fetch('/api/inspect-dat', { method: 'POST', body: buf });
  const j = await r.json();
  document.getElementById('datStatus').textContent = j.error
    ? ('Error: ' + j.error)
    : `NPWR: ${j.npwr} | Account: ${j.accountHex} | UID: ${j.uid} | Earned: ${j.earned}/${j.total}`;
}

async function shutdownApp() {
  await api('/api/shutdown', { method: 'POST', body: '{}' });
  document.getElementById('psnStatus').textContent = 'Application stopped. You can close this tab.';
}

refreshState();
</script>
</body>
</html>
"""


class AppState:
    def __init__(self, auth_base: Optional[str] = None, trophy_base: Optional[str] = None,
                 profile_base: Optional[str] = None, legacy_profile_base: Optional[str] = None,
                 search_base: Optional[str] = None) -> None:
        self.lock = threading.Lock()
        self.busy = False
        self.status = "Idle — ready to export PSN library."
        self.library: Optional[Dict[str, Any]] = None
        self.endpoints = {
            "auth_base": auth_base or psn_sync_cli.AUTH_BASE,
            "trophy_base": trophy_base or psn_sync_cli.TROPHY_BASE,
            "profile_base": profile_base or psn_sync_cli.PROFILE_BASE,
            "legacy_profile_base": legacy_profile_base or psn_sync_cli.LEGACY_PROFILE_BASE,
            "search_base": search_base or psn_sync_cli.SEARCH_BASE,
        }

    def snapshot(self) -> Dict[str, Any]:
        with self.lock:
            summary = None
            if self.library:
                earned = sum(
                    sum(1 for tr in t.get("trophies", []) if tr.get("earned"))
                    for t in self.library.get("titles", [])
                )
                acct = self.library.get("account") or {}
                summary = {
                    "onlineId": acct.get("onlineId", ""),
                    "accountHex": acct.get("accountHex", ""),
                    "titles": len(self.library.get("titles", [])),
                    "earned": earned,
                }
            return {
                "busy": self.busy,
                "status": self.status,
                "hasLibrary": self.library is not None,
                "summary": summary,
            }


def make_handler(state: AppState, stop_fn):
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, format, *args):
            return

        def _send_json(self, code: int, obj: Any) -> None:
            raw = json.dumps(obj).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def _read_body(self) -> bytes:
            n = int(self.headers.get("Content-Length", "0"))
            if n < 0 or n > 64 * 1024 * 1024:
                raise ValueError("Payload too large")
            return self.rfile.read(n)

        def do_GET(self):
            parsed = urllib.parse.urlparse(self.path)
            if parsed.path == "/":
                raw = GUI_HTML.encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)
                return
            if parsed.path == "/api/state":
                self._send_json(200, state.snapshot())
                return
            if parsed.path == "/api/download":
                with state.lock:
                    lib = state.library
                if not lib:
                    self._send_json(404, {"error": "No PSN export loaded yet"})
                    return
                raw = json.dumps(lib, indent=2, sort_keys=True).encode("utf-8")
                oid = (lib.get("account") or {}).get("onlineId") or "export"
                self.send_response(200)
                self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Content-Disposition", f'attachment; filename="psn-trophies-{oid}.json"')
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)
                return
            self._send_json(404, {"error": "Not found"})

        def do_POST(self):
            parsed = urllib.parse.urlparse(self.path)
            qs = urllib.parse.parse_qs(parsed.query)
            try:
                body = self._read_body()
            except Exception as e:
                self._send_json(400, {"error": str(e)})
                return

            if parsed.path == "/api/export":
                req = json.loads(body.decode("utf-8"))
                npsso = req.get("npsso", "")
                online_id = req.get("onlineId", "")
                with state.lock:
                    if state.busy:
                        self._send_json(409, {"error": "Export already running"})
                        return
                    state.busy = True
                    state.status = "Connecting to Sony PSN..."

                def worker():
                    try:
                        lib = psn_sync_cli.export_psn_library(
                            npsso,
                            target_online_id=online_id,
                            **state.endpoints,
                        )
                        with state.lock:
                            state.library = lib
                            state.status = f"Exported {len(lib['titles'])} titles cleanly."
                    except Exception as exc:
                        with state.lock:
                            state.status = f"Export failed: {exc}"
                    finally:
                        with state.lock:
                            state.busy = False

                threading.Thread(target=worker, daemon=True).start()
                self._send_json(200, {"ok": True})
                return

            if parsed.path == "/api/ps5/upload":
                req = json.loads(body.decode("utf-8"))
                host = (req.get("host") or "").strip()
                with state.lock:
                    lib = state.library
                if not host:
                    self._send_json(400, {"error": "Enter PS5 IP address"})
                    return
                if not lib:
                    self._send_json(400, {"error": "Export PSN library first"})
                    return
                try:
                    raw = json.dumps(lib, separators=(",", ":"), sort_keys=True).encode("utf-8")
                    psn_sync_cli.upload_json_to_ps5(host, 5912, raw)
                    self._send_json(200, {"ok": True, "message": f"Uploaded {len(lib['titles'])} titles to http://{host}:5912"})
                except Exception as exc:
                    self._send_json(400, {"error": str(exc)})
                return

            if parsed.path == "/api/ps5/cache-icons":
                req = json.loads(body.decode("utf-8"))
                host = (req.get("host") or "").strip()
                if not host:
                    self._send_json(400, {"error": "Enter PS5 IP address"})
                    return
                try:
                    ok, fail = psn_sync_cli.cache_icons_on_ps5(host, 5912)
                    self._send_json(200, {"ok": True, "message": f"Cached {ok} icons onto PS5 (failed={fail})"})
                except Exception as exc:
                    self._send_json(400, {"error": str(exc)})
                return

            if parsed.path == "/api/ps5/send-elf":
                host = (qs.get("host") or [""])[0].strip()
                if not host:
                    self._send_json(400, {"error": "Missing host parameter"})
                    return
                try:
                    import socket

                    with socket.create_connection((host, 9021), timeout=15) as sock:
                        sock.sendall(body)
                    self._send_json(200, {"ok": True, "message": f"Sent {len(body)} bytes to {host}:9021"})
                except Exception as exc:
                    self._send_json(400, {"error": str(exc)})
                return

            if parsed.path == "/api/inspect-dat":
                try:
                    info = parse_trptitle_dat_summary(body)
                    self._send_json(200, info)
                except Exception as exc:
                    self._send_json(400, {"error": str(exc)})
                return

            if parsed.path == "/api/shutdown":
                self._send_json(200, {"ok": True})
                threading.Thread(target=stop_fn, daemon=True).start()
                return

            self._send_json(404, {"error": "Not found"})

    return Handler


def main(argv: Optional[List[str]] = None) -> int:
    ap = argparse.ArgumentParser(description="PS5 Trophy Sync Cross-Platform GUI")
    ap.add_argument("--port", type=int, default=0, help="Local HTTP port (default: auto)")
    ap.add_argument("--no-browser", action="store_true", help="Do not auto-open browser")
    args = ap.parse_args(argv)

    state = AppState()
    srv_box: Dict[str, http.server.ThreadingHTTPServer] = {}

    def stop_srv():
        s = srv_box.get("srv")
        if s:
            s.shutdown()

    srv = http.server.ThreadingHTTPServer(("127.0.0.1", args.port), make_handler(state, stop_srv))
    srv_box["srv"] = srv
    port = srv.server_address[1]
    url = f"http://127.0.0.1:{port}/"
    print(f"[PS5 Trophy Sync] Open in browser: {url}")
    if not args.no_browser:
        webbrowser.open(url)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
