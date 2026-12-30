<p align="center">
  <img src="docs/assets/icon.png" width="128" height="128" alt="PS5 Trophy Suite Icon" />
</p>

<h1 align="center">PS5 Trophy Suite</h1>

<p align="center">
  Read-only PS5/PS4 trophy inspector for jailbroken PS5 consoles (FW 12.40 <code>elfldr</code>) + native Apple Silicon macOS companion app for PSN export and safe offline <code>TRPTITLE.DAT</code> inspection &amp; merging.
</p>

<p align="center">
  <a href="https://github.com/actions"><img src="https://img.shields.io/badge/PS5-elfldr%20FW%2012.40-0070d1" alt="PS5 elfldr" /></a>
  <img src="https://img.shields.io/badge/macOS-Apple%20Silicon%20arm64-111827" alt="macOS ARM64" />
  <img src="https://img.shields.io/badge/License-GPL--3.0--or--later-10b981" alt="GPL-3.0-or-later" />
</p>

---

## Components

| Component | Path | Purpose |
| :--- | :--- | :--- |
| **PS5 Trophy Viewer (`ps5-trophy-viewer.elf`)** | [`ps5-payload/`](ps5-payload) | Standalone PS5 `elfldr` payload that scans local PS5 (`TRPTITLE.DAT` / `TROPHY.UCP`) & PS4 (`trophy_local.db` / `TROPHY.TRP`) trophies read-only, registers a **Media** tab tile (`TRPV00001`), and serves an interactive Web UI on port `5912`. |
| **PS5 Trophy Sync (`PS5 Trophy Sync.app`)** | [`macos-app/`](macos-app) | Native SwiftUI ARM64 macOS app to export full PSN trophy libraries (`PS5`, `PS4`, `PS3`, `PS Vita`) in English (`Accept-Language: en-US`) with CDN icon URLs, inspect local `TRPTITLE.DAT` / `TROPHY.UCP` backups, and perform verified read/merge previews. |
| **Offline Icon Cache Helper** | [`ps5-payload/scripts/cache-psn-icons.py`](ps5-payload/scripts/cache-psn-icons.py) | Downloads PSN cover icons on Mac and pushes them to the PS5's `/data/psn-trophy-viewer/icons/` cache so icons load offline inside the PS5 browser without unblocking Sony DNS on the console. |
| **GitHub Pages Site** | [`docs/`](docs) | Static project showcase website ready for GitHub Pages (`Deploy from branch -> /docs`). |

---

## Key Features

- **Separate & Deduplicated Trophy Totals**:
  - **Original PSN Trophies** (`PS5`, `PS4`, `PS3/Vita` + `P / G / S / B`)
  - **Current Local PS5 Profile** (`/user/home/<UID>/trophy2` + `/user/home/<UID>/trophy/db/trophy_local.db`)
  - **Combined Total (`PSN ∪ Local`)** deduplicated strictly by `(npCommunicationId, trophyId)`
- **Media Tab Shortcut (`TRPV00001`)**: Automatically registers a tile in the PS5 **Media** tab (`applicationCategoryType: 65536`, `deeplinkUri: http://127.0.0.1:5912/`) and sends a system notification with the LAN URL.
- **Zero-Sony-Traffic PS5 Workflow (Recommended)**: Keep your jailbroken PS5 blocked from Sony servers, export your PSN JSON on Mac via **PS5 Trophy Sync**, upload once to the payload (saved to `/data/psn-trophy-viewer/psn-trophies.json`), and optionally sync cover icons via `cache-psn-icons.py`.
- **Direct NPSSO + Target Online ID Support**: Supports pasting raw 64-char `npsso` or `{"npsso":"..."}` JSON, plus an optional **Target Online ID** lookup for public PSN profiles (`Trophies / Gaming History = Anyone`).

---

## Quick Start

### 1. Build the PS5 Payload (`ps5-trophy-viewer.elf`)

Prerequisites on macOS (Homebrew):
```bash
brew install llvm@22 lld@22 openssl@3 sqlite socat unzip
```
*(Or on Ubuntu/Debian: `sudo apt install clang lld llvm sqlite3 libsqlite3-dev libssl-dev curl unzip socat`)*

Download pinned SDK & libraries (`ps5-payload-sdk` v0.42 + `pacbrew` v0.40.2) and build:
```bash
cd ps5-payload
./scripts/setup-deps.sh
make test
make ps5
```

Send to `elfldr` on your PS5 (default TCP port `9021`):
```bash
socat -t 99999999 - TCP:<PS5_IP>:9021 < dist/ps5-trophy-viewer.elf
```
Open `http://<PS5_IP>:5912` on your Mac/phone, or open **PS5 Trophy Viewer** from your PS5 **Media** tab (`http://127.0.0.1:5912`).

To cache PSN cover icons onto the PS5 for offline viewing in the console browser:
```bash
python3 ps5-payload/scripts/cache-psn-icons.py <PS5_IP>
```

### 2. Build the macOS App (`PS5 Trophy Sync.app`)

Requires Xcode Command Line Tools / Xcode on macOS 14+ (Apple Silicon):
```bash
cd macos-app
swift test
./scripts/build-app.sh
```
The signed standalone bundle is created at `macos-app/dist/PS5 Trophy Sync.app`.

---

## Safety & Architecture Notes

- **Strictly Read-Only on PS5 Trophy Data**: `ps5-trophy-viewer.elf` never modifies `/user/home/*/trophy2` or `/user/trophy` files. It only writes its own cache under `/data/psn-trophy-viewer/` and registers the `TRPV00001` Media shortcut directory under `/user/app/TRPV00001/`.
- **Why NPSSO Is Required for Live Sony Fetching**: Sony's official endpoints (`ca.account.sony.com` & `m.np.playstation.com`) require an OAuth `Bearer` token for all requests. To keep your jailbroken PS5 isolated from Sony servers, export your JSON on macOS first and upload it over your local LAN.

---

## Credits

- [`ps5-payload-dev/sdk`](https://github.com/ps5-payload-dev/sdk) & [`pacbrew-repo`](https://github.com/ps5-payload-dev/pacbrew-repo) — PS5 ELF toolchain & static `libcurl`/`OpenSSL`/`sqlite3` libraries
- [`kemalsanli/ps5-shortcut-payload-creator`](https://github.com/kemalsanli/ps5-shortcut-payload-creator) & [`itsPLK/ps5-payload-manager`](https://github.com/itsPLK/ps5-payload-manager) — Media tab `applicationCategoryType: 65536` shortcut registration pattern
- [`DaveGamble/cJSON`](https://github.com/DaveGamble/cJSON) — Lightweight JSON parser/serializer (MIT)
- [`achievements-app/psn-api`](https://github.com/achievements-app/psn-api) — Sony PSN OAuth & Trophy API v1 documentation
