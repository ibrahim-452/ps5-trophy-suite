#!/usr/bin/env python3
"""Download Sony CDN game icons on Mac and cache them onto PS5 Trophy Viewer for offline PS5 browsing."""

import concurrent.futures
import json
import os
import ssl
import sys
import urllib.error
import urllib.request

SSL_CTX = (
    ssl.create_default_context(cafile="/etc/ssl/cert.pem")
    if os.path.exists("/etc/ssl/cert.pem")
    else ssl.create_default_context()
)


def fetch_bytes(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    ctx = SSL_CTX if url.startswith("https://") else None
    with urllib.request.urlopen(req, timeout=20, context=ctx) as resp:
        return resp.read()


def upload_icon(base: str, npwr: str, img: bytes) -> None:
    req = urllib.request.Request(f"{base}/api/icon?npwr={npwr}", data=img, method="POST")
    with urllib.request.urlopen(req, timeout=20) as resp:
        if resp.status != 200:
            raise RuntimeError(f"PS5 returned HTTP {resp.status}")


def main() -> int:
    if len(sys.argv) < 2:
        print(f"Usage: {sys.argv[0]} <PS5_IP> [port=5912]")
        return 1
    host = sys.argv[1]
    port = int(sys.argv[2]) if len(sys.argv) > 2 else 5912
    base = f"http://{host}:{port}"

    games = json.loads(fetch_bytes(f"{base}/api/games?limit=1000").decode())["games"]
    todo = [g for g in games if g.get("iconUrl") and not g.get("hasUcpIcon") and not g.get("hasCachedIcon")]
    print(f"Found {len(games)} titles, {len(todo)} missing offline icons on PS5...")
    if not todo:
        print("All available icons are already cached!")
        return 0

    # Preflight first icon cleanly so any endpoint/SSL mismatch is obvious immediately
    first = todo[0]
    try:
        img0 = fetch_bytes(first["iconUrl"])
    except Exception as e:
        print(f"Error downloading icon from Sony CDN ({first['iconUrl']}): {e}")
        return 1
    try:
        upload_icon(base, first["npwr"], img0)
    except urllib.error.HTTPError as e:
        body = e.read().decode(errors="replace")
        print(f"Error uploading icon to {base}/api/icon ({e.code}): {body}")
        if e.code == 404:
            print("Note: The PS5 is still running an older ps5-trophy-viewer.elf without POST /api/icon.")
            print("Re-send the updated ps5-trophy-viewer.elf (or try port 5913 if two copies ran) and retry.")
        return 1
    except Exception as e:
        print(f"Error uploading icon to PS5: {e}")
        return 1

    ok = 1
    fail = 0
    first_err = None

    def sync_one(g: dict):
        try:
            img = fetch_bytes(g["iconUrl"])
            upload_icon(base, g["npwr"], img)
            return True, None
        except Exception as e:
            return False, f"{g['npwr']}: {e}"

    rest = todo[1:]
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        for idx, (good, err) in enumerate(pool.map(sync_one, rest), 2):
            if good:
                ok += 1
            else:
                fail += 1
                if not first_err:
                    first_err = err
            if idx % 25 == 0 or idx == len(todo):
                print(f"  {idx}/{len(todo)} (cached={ok}, failed={fail})")

    if first_err:
        print(f"First error detail: {first_err}")
    print(f"Done! Cached {ok} icons to PS5 (/data/psn-trophy-viewer/icons/).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
