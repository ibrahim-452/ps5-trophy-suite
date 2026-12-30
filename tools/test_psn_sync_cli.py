#!/usr/bin/env python3
"""Unit tests for cross-platform tools/psn_sync_cli.py (runs on Windows, Linux, and macOS)."""

import http.server
import json
import os
import socket
import tempfile
import threading
import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import psn_sync_cli  # noqa: E402


class MockSonyHandler(http.server.BaseHTTPRequestHandler):
    seen_accept_languages = []

    def log_message(self, format, *args):
        return

    def do_GET(self):
        if "Accept-Language" in self.headers:
            MockSonyHandler.seen_accept_languages.append(self.headers["Accept-Language"])

        if self.path.startswith("/authorize"):
            self.send_response(302)
            self.send_header("Location", "com.scee.psxandroid.scecompcall://redirect/?code=authcode99")
            self.end_headers()
            return
        if self.path.startswith("/SampleTarget/profile2"):
            body = json.dumps({"profile": {"accountId": "1234567890", "onlineId": "SampleTarget"}}).encode()
            self.send_response(200)
            self.end_headers()
            self.wfile.write(body)
            return
        if self.path == "/v1/users/1234567890/trophyTitles?limit=100&offset=0":
            body = json.dumps(
                {
                    "trophyTitles": [
                        {
                            "npCommunicationId": "NPWR11111_00",
                            "npServiceName": "trophy2",
                            "trophyTitleName": "Test PS5 Title",
                            "trophyTitlePlatform": "PS5",
                            "trophyTitleIconUrl": "https://image.api.playstation.com/cover.png",
                            "trophySetVersion": "01.00",
                        }
                    ]
                }
            ).encode()
            self.send_response(200)
            self.end_headers()
            self.wfile.write(body)
            return
        if self.path.startswith("/v1/npCommunicationIds/NPWR11111_00/"):
            body = json.dumps(
                {
                    "trophies": [
                        {
                            "trophyId": 0,
                            "trophyType": "platinum",
                            "trophyHidden": False,
                            "trophyName": "All Trophies",
                            "trophyDetail": "Earn all trophies",
                            "trophyIconUrl": "https://image.api.playstation.com/t0.png",
                        }
                    ]
                }
            ).encode()
            self.send_response(200)
            self.end_headers()
            self.wfile.write(body)
            return
        if self.path.startswith("/v1/users/1234567890/npCommunicationIds/NPWR11111_00/"):
            body = json.dumps(
                {
                    "trophies": [
                        {
                            "trophyId": 0,
                            "trophyType": "platinum",
                            "earned": True,
                            "earnedDateTime": "2026-08-10T12:00:00Z",
                        }
                    ]
                }
            ).encode()
            self.send_response(200)
            self.end_headers()
            self.wfile.write(body)
            return

        self.send_response(404)
        self.end_headers()

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        _ = self.rfile.read(length)
        if self.path == "/token":
            body = json.dumps({"access_token": "tok_abc", "refresh_token": "ref_xyz", "expires_in": 3600}).encode()
            self.send_response(200)
            self.end_headers()
            self.wfile.write(body)
            return
        self.send_response(404)
        self.end_headers()


class TestPsnSyncCli(unittest.TestCase):
    def test_normalize_npsso(self):
        raw64 = "a" * 64
        self.assertEqual(psn_sync_cli.normalize_npsso(raw64), raw64)
        self.assertEqual(psn_sync_cli.normalize_npsso(f'  {{"npsso": "{raw64}"}}  '), raw64)
        with self.assertRaises(ValueError):
            psn_sync_cli.normalize_npsso("short")

    def test_export_with_target_online_id_and_english_headers(self):
        MockSonyHandler.seen_accept_languages.clear()
        srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), MockSonyHandler)
        port = srv.server_address[1]
        thr = threading.Thread(target=srv.serve_forever, daemon=True)
        thr.start()
        try:
            base = f"http://127.0.0.1:{port}"
            lib = psn_sync_cli.export_psn_library(
                f'{{"npsso":"{"b" * 64}"}}',
                target_online_id="SampleTarget",
                auth_base=base,
                trophy_base=base,
                profile_base=base,
                legacy_profile_base=base,
                search_base=base,
            )
            self.assertEqual(lib["schema"], "ps5-trophy-sync.psn-export")
            self.assertEqual(lib["account"]["onlineId"], "SampleTarget")
            self.assertEqual(len(lib["titles"]), 1)
            self.assertEqual(lib["titles"][0]["title"]["iconUrl"], "https://image.api.playstation.com/cover.png")
            self.assertTrue(lib["titles"][0]["trophies"][0]["earned"])
            self.assertTrue(all(v == "en-US" for v in MockSonyHandler.seen_accept_languages))
        finally:
            srv.shutdown()
            srv.server_close()

    def test_send_elf_tcp(self):
        received = []
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        port = listener.getsockname()[1]

        def accept_one():
            conn, _ = listener.accept()
            with conn:
                received.append(conn.recv(1024))

        t = threading.Thread(target=accept_one, daemon=True)
        t.start()
        try:
            with tempfile.NamedTemporaryFile(delete=False) as tf:
                tf.write(b"\x7fELF_TEST")
                p = tf.name
            sent = psn_sync_cli.send_elf_to_ps5("127.0.0.1", port, p)
            self.assertEqual(sent, 9)
            t.join(timeout=2)
            self.assertEqual(received[0], b"\x7fELF_TEST")
        finally:
            listener.close()
            if os.path.exists(p):
                os.remove(p)


if __name__ == "__main__":
    unittest.main()
