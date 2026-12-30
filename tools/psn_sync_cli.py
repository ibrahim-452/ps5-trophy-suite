#!/usr/bin/env python3
"""Cross-platform (Windows / Linux / macOS) PSN Trophy Exporter & PS5 Helper CLI.

Zero third-party dependencies — uses Python 3 standard library only.

Subcommands:
  export      Fetch PS5/PS4/PS3/Vita trophies via NPSSO (and optional --online-id) in en-US
  upload      Upload an exported PSN JSON file to the PS5 payload
  cache-icons Download PSN cover icons and cache them on PS5 (/data/psn-trophy-viewer/icons/)
  send-elf    Stream ps5-trophy-viewer.elf to PS5 elfldr (default port 9021)
"""

from __future__ import annotations

import argparse
import concurrent.futures
import datetime as dt
import json
import os
import socket
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Dict, List, Optional, Tuple


AUTH_BASE = "https://ca.account.sony.com/api/authz/v3/oauth"
TROPHY_BASE = "https://m.np.playstation.com/api/trophy"
PROFILE_BASE = "https://m.np.playstation.com/api/userProfile/v1/internal/users"
LEGACY_PROFILE_BASE = "https://us-prof.np.community.playstation.net/userProfile/v1/users"
SEARCH_BASE = "https://m.np.playstation.com/api/search"
CLIENT_ID = "09515159-7237-4370-9b40-3806e67c0891"
REDIRECT_URI = "com.scee.psxandroid.scecompcall://redirect"
SCOPE = "psn:mobile.v2.core psn:clientapp"
BASIC_AUTH = "Basic MDk1MTUxNTktNzIzNy00MzcwLTliNDAtMzgwNmU2N2MwODkxOnVjUGprYTV0bnRCMktxc1A="
USER_AGENT = "com.scee.psxandroid/26.2.0"


def make_ssl_context() -> ssl.SSLContext:
    if os.path.exists("/etc/ssl/cert.pem"):
        return ssl.create_default_context(cafile="/etc/ssl/cert.pem")
    return ssl.create_default_context()


SSL_CTX = make_ssl_context()


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


_NO_REDIRECT_OPENER = urllib.request.build_opener(
    _NoRedirect(), urllib.request.HTTPSHandler(context=SSL_CTX)
)


def normalize_npsso(raw: str) -> str:
    text = raw.strip()
    if text.startswith("{"):
        try:
            obj = json.loads(text)
            if isinstance(obj, dict) and isinstance(obj.get("npsso"), str):
                text = obj["npsso"]
        except json.JSONDecodeError:
            pass
    cleaned = "".join(ch for ch in text if not ch.isspace() and ch not in ('"', "'"))
    if len(cleaned) < 32:
        raise ValueError("Invalid NPSSO token (expected 64-character token or {\"npsso\":\"...\"})")
    return cleaned


def account_id_to_hex(dec_id: str) -> str:
    return f"{int(dec_id):016x}"


def normalize_grade(raw: str) -> str:
    low = (raw or "").strip().lower()
    if low in ("p", "platinum"):
        return "P"
    if low in ("g", "gold"):
        return "G"
    if low in ("s", "silver"):
        return "S"
    return "B"


def http_req(
    url: str,
    headers: Optional[Dict[str, str]] = None,
    data: Optional[bytes] = None,
    method: Optional[str] = None,
    follow_redirects: bool = True,
    timeout: int = 30,
) -> Tuple[int, Dict[str, str], bytes]:
    req = urllib.request.Request(url, data=data, method=method or ("POST" if data is not None else "GET"))
    for k, v in (headers or {}).items():
        req.add_header(k, v)
    req.add_header("User-Agent", USER_AGENT)

    try:
        if not follow_redirects and url.startswith("https://"):
            resp = _NO_REDIRECT_OPENER.open(req, timeout=timeout)
        elif not follow_redirects:
            opener = urllib.request.build_opener(_NoRedirect())
            resp = opener.open(req, timeout=timeout)
        elif url.startswith("https://"):
            resp = urllib.request.urlopen(req, timeout=timeout, context=SSL_CTX)
        else:
            resp = urllib.request.urlopen(req, timeout=timeout)
        with resp:
            hdrs = {k.lower(): v for k, v in resp.headers.items()}
            return resp.status, hdrs, resp.read()
    except urllib.error.HTTPError as e:
        hdrs = {k.lower(): v for k, v in e.headers.items()} if e.headers else {}
        body = e.read() if e.fp else b""
        return e.code, hdrs, body


def exchange_npsso_for_token(npsso: str, auth_base: str = AUTH_BASE) -> str:
    qs = urllib.parse.urlencode(
        {
            "access_type": "offline",
            "client_id": CLIENT_ID,
            "redirect_uri": REDIRECT_URI,
            "response_type": "code",
            "scope": SCOPE,
        }
    )
    status, hdrs, _ = http_req(
        f"{auth_base}/authorize?{qs}",
        headers={"Cookie": f"npsso={npsso}"},
        follow_redirects=False,
    )
    loc = hdrs.get("location", "")
    parsed_qs = urllib.parse.parse_qs(urllib.parse.urlparse(loc).query)
    code = (parsed_qs.get("code") or [""])[0]
    if not code:
        err = (parsed_qs.get("error") or [""])[0]
        raise RuntimeError(f"Sony rejected NPSSO (HTTP {status}{': ' + err if err else ''})")

    form = urllib.parse.urlencode(
        {
            "code": code,
            "redirect_uri": REDIRECT_URI,
            "grant_type": "authorization_code",
            "token_format": "jwt",
        }
    ).encode("utf-8")
    t_status, _, t_body = http_req(
        f"{auth_base}/token",
        headers={
            "Content-Type": "application/x-www-form-urlencoded",
            "Authorization": BASIC_AUTH,
        },
        data=form,
    )
    if t_status < 200 or t_status >= 300:
        raise RuntimeError(f"OAuth token exchange failed (HTTP {t_status})")
    tok = json.loads(t_body.decode("utf-8"))
    access_token = tok.get("access_token", "")
    if not access_token:
        raise RuntimeError("OAuth response missing access_token")
    return access_token


def _bearer_get_json(url: str, bearer_headers: Dict[str, str]) -> Any:
    status, _, body = http_req(url, headers=bearer_headers)
    if status < 200 or status >= 300:
        raise RuntimeError(f"HTTP {status} from {url}")
    return json.loads(body.decode("utf-8"))


def resolve_target_account(
    online_id: str,
    bearer_headers: Dict[str, str],
    legacy_profile_base: str = LEGACY_PROFILE_BASE,
    search_base: str = SEARCH_BASE,
) -> Tuple[str, str, str]:
    esc = urllib.parse.quote(online_id, safe="")
    try:
        prof = _bearer_get_json(
            f"{legacy_profile_base}/{esc}/profile2?fields=npId,onlineId,accountId",
            bearer_headers,
        )
        p = prof.get("profile", prof) if isinstance(prof, dict) else {}
        aid = str(p.get("accountId", ""))
        oid = str(p.get("onlineId", online_id))
        if aid:
            return aid, account_id_to_hex(aid), oid
    except Exception:
        pass

    payload = json.dumps(
        {"searchTerm": online_id, "domainRequests": [{"domain": "SocialAllAccounts"}]}
    ).encode("utf-8")
    hdr = dict(bearer_headers)
    hdr["Content-Type"] = "application/json"
    st, _, body = http_req(f"{search_base}/v1/universalSearch", headers=hdr, data=payload)
    if 200 <= st < 300:
        res = json.loads(body.decode("utf-8"))
        for dr in res.get("domainResponses") or []:
            for item in dr.get("results") or []:
                meta = item.get("socialMetadata") or {}
                aid = str(meta.get("accountId", ""))
                oid = str(meta.get("onlineId", ""))
                if aid and oid.lower() == online_id.lower():
                    return aid, account_id_to_hex(aid), oid
    raise RuntimeError(f"Could not find PSN Online ID '{online_id}'")


def export_psn_library(
    npsso_raw: str,
    target_online_id: str = "",
    ps5_only: bool = False,
    auth_base: str = AUTH_BASE,
    trophy_base: str = TROPHY_BASE,
    profile_base: str = PROFILE_BASE,
    legacy_profile_base: str = LEGACY_PROFILE_BASE,
    search_base: str = SEARCH_BASE,
) -> Dict[str, Any]:
    npsso = normalize_npsso(npsso_raw)
    token = exchange_npsso_for_token(npsso, auth_base=auth_base)
    bearer_hdr = {
        "Authorization": f"Bearer {token}",
        "Accept-Language": "en-US",
    }

    target = target_online_id.strip()
    if target and target.lower() != "me":
        user_key, account_hex, online_id = resolve_target_account(
            target, bearer_hdr, legacy_profile_base=legacy_profile_base, search_base=search_base
        )
        account_id = user_key
    else:
        user_key = "me"
        summary = _bearer_get_json(f"{trophy_base}/v1/users/me/trophySummary", bearer_hdr)
        account_id = str(summary.get("accountId", ""))
        account_hex = account_id_to_hex(account_id) if account_id else ""
        online_id = ""
        if account_id:
            try:
                p = _bearer_get_json(f"{profile_base}/{account_id}/profiles", bearer_hdr)
                online_id = str(p.get("onlineId") or (p.get("profile") or {}).get("onlineId") or "")
            except Exception:
                pass

    titles_raw: List[Dict[str, Any]] = []
    offset = 0
    while True:
        page = _bearer_get_json(
            f"{trophy_base}/v1/users/{user_key}/trophyTitles?limit=100&offset={offset}",
            bearer_hdr,
        )
        items = page.get("trophyTitles") or []
        titles_raw.extend(items)
        next_off = page.get("nextOffset")
        if isinstance(next_off, int) and next_off > offset:
            offset = next_off
        else:
            break

    now_iso = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
    acct_obj = {
        "accountHex": account_hex,
        "accountId": account_id,
        "onlineId": online_id,
    }

    exported_titles: List[Dict[str, Any]] = []
    total = len(titles_raw)
    for idx, t in enumerate(titles_raw, 1):
        npwr = t.get("npCommunicationId", "")
        platform = t.get("trophyTitlePlatform") or "PS4"
        service = t.get("npServiceName") or ("trophy2" if "PS5" in platform else "trophy")
        if ps5_only and not (service == "trophy2" and "PS5" in platform.split(",")):
            continue

        print(f"  [{idx}/{total}] {t.get('trophyTitleName', npwr)} ({platform})")
        by_id: Dict[int, Dict[str, Any]] = {}

        m_off = 0
        while True:
            mp = _bearer_get_json(
                f"{trophy_base}/v1/npCommunicationIds/{npwr}/trophyGroups/all/trophies?npServiceName={service}&limit=100&offset={m_off}",
                bearer_hdr,
            )
            for item in mp.get("trophies") or []:
                tid = int(item["trophyId"])
                entry: Dict[str, Any] = {
                    "description": item.get("trophyDetail") or "",
                    "earned": False,
                    "grade": normalize_grade(item.get("trophyType", "bronze")),
                    "hidden": bool(item.get("trophyHidden", False)),
                    "id": tid,
                    "name": item.get("trophyName") or f"Trophy #{tid}",
                }
                if item.get("trophyIconUrl"):
                    entry["iconUrl"] = item["trophyIconUrl"]
                by_id[tid] = entry
            nxt = mp.get("nextOffset")
            if isinstance(nxt, int) and nxt > m_off:
                m_off = nxt
            else:
                break

        e_off = 0
        while True:
            ep = _bearer_get_json(
                f"{trophy_base}/v1/users/{user_key}/npCommunicationIds/{npwr}/trophyGroups/all/trophies?npServiceName={service}&limit=100&offset={e_off}",
                bearer_hdr,
            )
            for item in ep.get("trophies") or []:
                tid = int(item["trophyId"])
                tr = by_id.setdefault(
                    tid,
                    {
                        "description": "",
                        "earned": False,
                        "grade": normalize_grade(item.get("trophyType", "bronze")),
                        "hidden": False,
                        "id": tid,
                        "name": f"Trophy #{tid}",
                    },
                )
                earned = bool(item.get("earned", False))
                tr["earned"] = earned
                if earned and item.get("earnedDateTime"):
                    tr["earnedDateTime"] = item["earnedDateTime"]
            nxt = ep.get("nextOffset")
            if isinstance(nxt, int) and nxt > e_off:
                e_off = nxt
            else:
                break

        title_meta: Dict[str, Any] = {
            "name": t.get("trophyTitleName") or npwr,
            "npCommunicationId": npwr,
            "npServiceName": service,
            "platform": platform,
            "trophySetVersion": t.get("trophySetVersion") or "01.00",
        }
        if t.get("trophyTitleIconUrl"):
            title_meta["iconUrl"] = t["trophyTitleIconUrl"]

        exported_titles.append(
            {
                "account": acct_obj,
                "downloadedAt": now_iso,
                "schema": "kik-trophy.psn-backup",
                "title": title_meta,
                "trophies": [by_id[k] for k in sorted(by_id)],
            }
        )

    return {
        "account": acct_obj,
        "exportedAt": now_iso,
        "schema": "ps5-trophy-sync.psn-export",
        "version": 1,
        "titles": exported_titles,
    }


def upload_json_to_ps5(host: str, port: int, json_bytes: bytes) -> None:
    url = f"http://{host}:{port}/api/psn/upload"
    status, _, body = http_req(
        url, headers={"Content-Type": "application/json"}, data=json_bytes, method="POST"
    )
    if status != 200:
        raise RuntimeError(f"PS5 upload failed (HTTP {status}): {body.decode(errors='replace')}")


def cache_icons_on_ps5(host: str, port: int) -> Tuple[int, int]:
    base = f"http://{host}:{port}"
    _, _, raw = http_req(f"{base}/api/games?limit=1000")
    games = json.loads(raw.decode("utf-8"))["games"]
    todo = [g for g in games if g.get("iconUrl") and not g.get("hasUcpIcon") and not g.get("hasCachedIcon")]
    print(f"Found {len(games)} titles, {len(todo)} missing offline icons on PS5...")
    if not todo:
        return 0, 0

    def push_one(g: Dict[str, Any]) -> bool:
        try:
            st, _, img = http_req(g["iconUrl"], timeout=20)
            if st != 200:
                return False
            ust, _, _ = http_req(f"{base}/api/icon?npwr={g['npwr']}", data=img, method="POST", timeout=20)
            return ust == 200
        except Exception:
            return False

    ok = 0
    fail = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        for idx, res in enumerate(pool.map(push_one, todo), 1):
            if res:
                ok += 1
            else:
                fail += 1
            if idx % 25 == 0 or idx == len(todo):
                print(f"  {idx}/{len(todo)} (cached={ok}, failed={fail})")
    return ok, fail


def send_elf_to_ps5(host: str, port: int, elf_path: str) -> int:
    with open(elf_path, "rb") as f:
        data = f.read()
    with socket.create_connection((host, port), timeout=15) as sock:
        sock.sendall(data)
    return len(data)


def main(argv: Optional[List[str]] = None) -> int:
    ap = argparse.ArgumentParser(description="PS5 Trophy Suite Cross-Platform CLI (Windows / Linux / macOS)")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_exp = sub.add_parser("export", help="Download PSN trophies (en-US) via NPSSO")
    p_exp.add_argument("--npsso", required=True, help="64-char NPSSO or {\"npsso\":\"...\"} JSON")
    p_exp.add_argument("--online-id", default="", help="Optional public Target Online ID")
    p_exp.add_argument("--ps5-only", action="store_true", help="Only export PS5 (trophy2) titles")
    p_exp.add_argument("-o", "--output", default="psn-trophies.json", help="Output JSON path")
    p_exp.add_argument("--upload-to", default="", help="Optionally upload directly to PS5 IP")
    p_exp.add_argument("--port", type=int, default=5912, help="PS5 payload HTTP port (default 5912)")

    p_up = sub.add_parser("upload", help="Upload an existing PSN JSON file to PS5")
    p_up.add_argument("host", help="PS5 IP address")
    p_up.add_argument("json_file", help="Path to psn-trophies*.json")
    p_up.add_argument("--port", type=int, default=5912)

    p_ico = sub.add_parser("cache-icons", help="Download & cache PSN cover icons onto PS5")
    p_ico.add_argument("host", help="PS5 IP address")
    p_ico.add_argument("--port", type=int, default=5912)

    p_elf = sub.add_parser("send-elf", help="Send ps5-trophy-viewer.elf to PS5 elfldr")
    p_elf.add_argument("host", help="PS5 IP address")
    p_elf.add_argument("elf_file", help="Path to ps5-trophy-viewer.elf")
    p_elf.add_argument("--port", type=int, default=9021)

    args = ap.parse_args(argv)
    if args.cmd == "export":
        lib = export_psn_library(args.npsso, target_online_id=args.online_id, ps5_only=args.ps5_only)
        raw = json.dumps(lib, indent=2, sort_keys=True).encode("utf-8")
        with open(args.output, "wb") as f:
            f.write(raw)
        print(f"Saved {len(lib['titles'])} titles to {args.output}")
        if args.upload_to:
            upload_json_to_ps5(args.upload_to, args.port, raw)
            print(f"Uploaded PSN JSON to http://{args.upload_to}:{args.port}")
        return 0
    if args.cmd == "upload":
        with open(args.json_file, "rb") as f:
            raw = f.read()
        upload_json_to_ps5(args.host, args.port, raw)
        print(f"Uploaded {args.json_file} to http://{args.host}:{args.port}")
        return 0
    if args.cmd == "cache-icons":
        ok, fail = cache_icons_on_ps5(args.host, args.port)
        print(f"Cached {ok} icons (failed={fail})")
        return 0
    if args.cmd == "send-elf":
        nbytes = send_elf_to_ps5(args.host, args.port, args.elf_file)
        print(f"Sent {nbytes} bytes to {args.host}:{args.port}")
        return 0
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
