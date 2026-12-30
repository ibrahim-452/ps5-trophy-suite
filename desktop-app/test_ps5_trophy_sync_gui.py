#!/usr/bin/env python3
"""Unit tests for cross-platform desktop-app/ps5_trophy_sync_gui.py."""

import hashlib
import http.server
import json
import struct
import sys
import threading
import time
import unittest
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "desktop-app"))
sys.path.insert(0, str(ROOT / "tools"))

import ps5_trophy_sync_gui as gui  # noqa: E402
from test_psn_sync_cli import MockSonyHandler  # noqa: E402


def build_synthetic_t2pd_py(npwr: str = "NPWR21175_00") -> bytes:
    blocks = 2
    logical = bytearray(blocks * 1024)
    logical[:4] = b"T2TD"
    struct.pack_into(">II", logical, 4, 0x10000, 9)
    struct.pack_into(">IIIIQ", logical, 0x30, 0x800, 80, 0, 1, 0x300)
    logical[0x260:0x26C] = npwr.encode("ascii")

    ticks = (1786379799 + 62135596800) * 1_000_000
    struct.pack_into(">II", logical, 0x300 + 16, 0, 1)
    struct.pack_into(">Q", logical, 0x300 + 32, ticks)

    out = bytearray(64 + blocks * 1056)
    out[:4] = b"T2PD"
    struct.pack_into(">IQ", out, 4, 0x10000, 1056)
    struct.pack_into(">Q", out, 32, blocks)
    logical[0x200 - 64 : 0x208 - 64] = bytes.fromhex("0123456789abcdef")
    logical[0x208 - 64 : 0x20C - 64] = bytes.fromhex("10000001")
    for i in range(blocks):
        chunk = bytes(logical[i * 1024 : (i + 1) * 1024])
        off = 64 + i * 1056
        out[off : off + 1024] = chunk
        out[off + 1024 : off + 1056] = hashlib.sha256(chunk).digest()
    return bytes(out)


class TestDesktopGui(unittest.TestCase):
    def test_parse_trptitle_dat(self):
        dat = build_synthetic_t2pd_py()
        info = gui.parse_trptitle_dat_summary(dat)
        self.assertEqual(info["npwr"], "NPWR21175_00")
        self.assertEqual(info["accountHex"], "0123456789abcdef")
        self.assertEqual(info["uid"], "10000001")
        self.assertEqual(info["earned"], 1)
        self.assertEqual(info["trophies"][0]["unlockedAt"], "2026-08-10T16:36:39Z")

    def test_gui_server_flow(self):
        sony_srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), MockSonyHandler)
        sony_port = sony_srv.server_address[1]
        threading.Thread(target=sony_srv.serve_forever, daemon=True).start()

        base = f"http://127.0.0.1:{sony_port}"
        state = gui.AppState(
            auth_base=base,
            trophy_base=base,
            profile_base=base,
            legacy_profile_base=base,
            search_base=base,
        )
        gui_srv = None

        def stop_fn():
            if gui_srv:
                gui_srv.shutdown()

        gui_srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), gui.make_handler(state, stop_fn))
        gport = gui_srv.server_address[1]
        t = threading.Thread(target=gui_srv.serve_forever, daemon=True)
        t.start()

        try:
            home = urllib.request.urlopen(f"http://127.0.0.1:{gport}/").read().decode()
            self.assertIn("PS5 Trophy Sync (Cross-Platform)", home)

            req = urllib.request.Request(
                f"http://127.0.0.1:{gport}/api/export",
                data=json.dumps({"npsso": "c" * 64, "onlineId": "SampleTarget"}).encode(),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            urllib.request.urlopen(req).read()

            for _ in range(30):
                st = json.loads(urllib.request.urlopen(f"http://127.0.0.1:{gport}/api/state").read().decode())
                if not st["busy"] and st["hasLibrary"]:
                    break
                time.sleep(0.05)

            self.assertTrue(st["hasLibrary"])
            self.assertEqual(st["summary"]["onlineId"], "SampleTarget")
            self.assertEqual(st["summary"]["titles"], 1)

            dat_req = urllib.request.Request(
                f"http://127.0.0.1:{gport}/api/inspect-dat", data=build_synthetic_t2pd_py(), method="POST"
            )
            dat_res = json.loads(urllib.request.urlopen(dat_req).read().decode())
            self.assertEqual(dat_res["npwr"], "NPWR21175_00")

            stop_req = urllib.request.Request(
                f"http://127.0.0.1:{gport}/api/shutdown", data=b"{}", method="POST"
            )
            urllib.request.urlopen(stop_req).read()
            t.join(timeout=3)
        finally:
            gui_srv.server_close()
            sony_srv.shutdown()
            sony_srv.server_close()


if __name__ == "__main__":
    unittest.main()
