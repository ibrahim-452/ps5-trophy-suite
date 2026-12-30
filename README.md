<p align="center">
  <img src="docs/assets/icon.png" width="128" height="128" alt="PS5 Trophy Suite Icon" />
</p>

<h1 align="center">PS5 Trophy Suite</h1>

<p align="center">
  Cross-platform PSN &amp; local PS5/PS4 trophy viewer for jailbroken PS5 consoles (FW 12.40 <code>elfldr</code>) with companion tooling for <b>Windows</b>, <b>Linux</b>, and <b>macOS</b>.
</p>

<p align="center">
  <a href="https://ibrahim-452.github.io/ps5-trophy-suite/"><img src="https://img.shields.io/badge/Docs-GitHub%20Pages-06b6d4" alt="GitHub Pages" /></a>
  <a href="https://github.com/ibrahim-452/ps5-trophy-suite/actions"><img src="https://img.shields.io/badge/CI-GitHub%20Actions-0070d1" alt="CI" /></a>
  <img src="https://img.shields.io/badge/PS5-elfldr%20FW%2012.40-0070d1" alt="PS5 elfldr" />
  <img src="https://img.shields.io/badge/Windows-10%2F11%20CLI%20%2B%20PowerShell-2563eb" alt="Windows" />
  <img src="https://img.shields.io/badge/Linux-x86__64%20%2F%20arm64-f59e0b" alt="Linux" />
  <img src="https://img.shields.io/badge/macOS-Apple%20Silicon%20arm64-111827" alt="macOS ARM64" />
  <img src="https://img.shields.io/badge/License-GPL--3.0--or--later-10b981" alt="GPL-3.0-or-later" />
</p>

---

## Supported Systems & Components

| Platform | Component | Path | What It Does |
| :--- | :--- | :--- | :--- |
| **PS5 (FW 12.40)** | **PS5 Trophy Viewer (`ps5-trophy-viewer.elf`)** | [`ps5-payload/`](ps5-payload) | Read-only scanner for local PS5 (`TRPTITLE.DAT` / `TROPHY.UCP`) & PS4 (`trophy_local.db` / `TROPHY.TRP`) trophies, Media tab shortcut (`TRPV00001`), and Web UI on port `5912`. |
| **Windows / Linux / macOS** | **PS5 Trophy Sync Desktop GUI** | [`desktop-app/`](desktop-app) | Standalone browser-launched Trophy Sync GUI (prebuilt `.exe` for Windows, binary for Linux, or `python3 desktop-app/ps5_trophy_sync_gui.py`) with PSN `en-US` export, PS5 upload, icon sync, `.elf` sender, and `TRPTITLE.DAT` inspection. |
| **Windows / Linux / macOS** | **Cross-Platform CLI (`psn_sync_cli.py`)** | [`tools/psn_sync_cli.py`](tools/psn_sync_cli.py) | Zero-dependency Python 3 CLI to export PSN trophies (`en-US` + icons), look up public Online IDs, upload JSON to PS5, cache icons onto PS5, and stream `.elf` payloads to `elfldr`. |
| **Windows 10/11** | **PowerShell Sender (`ps5-send.ps1`)** | [`tools/ps5-send.ps1`](tools/ps5-send.ps1) | Sends `ps5-trophy-viewer.elf` to `elfldr` port `9021` using built-in PowerShell/.NET (no `socat` or WSL required). |
| **macOS 14+ (Apple Silicon)** | **PS5 Trophy Sync (`PS5 Trophy Sync.app`)** | [`macos-app/`](macos-app) | Native SwiftUI desktop app for PSN JSON export, offline `TRPTITLE.DAT` / `TROPHY.UCP` inspection, and safe dual-copy merge previews. |
| **Web / GitHub Pages** | **Project Website** | [`docs/`](docs) | Static showcase site with multi-OS tabs (`Deploy from branch -> /docs`). |

---

## Key Features

- **Separate & Deduplicated Trophy Totals**:
  - **Original PSN Trophies** (`PS5`, `PS4`, `PS3/Vita` + `P / G / S / B`)
  - **Current Local PS5 Profile** (`/user/home/<UID>/trophy2` + `/user/home/<UID>/trophy/db/trophy_local.db`)
  - **Combined Total (`PSN ∪ Local`)** deduplicated strictly by `(npCommunicationId, trophyId)`
- **Media Tab Shortcut (`TRPV00001`)**: Automatically registers a tile in the PS5 **Media** tab (`applicationCategoryType: 65536`, `deeplinkUri: http://127.0.0.1:5912/`) and sends a system toast notification with the LAN URL.
- **Zero-Sony-Traffic PS5 Workflow**: Keep your jailbroken PS5 blocked from Sony servers, export your PSN JSON in English (`Accept-Language: en-US`) on Windows/Linux/macOS, upload once to the payload, and cache icons onto the PS5 over LAN.
- **Direct NPSSO + Target Online ID Support**: Accepts raw 64-char `npsso` or `{"npsso":"..."}` JSON, plus optional public **Target Online ID** lookup.

---

## Quick Start by Operating System

### Windows 10 / 11

Download **`PS5-Trophy-Sync-Windows-x64.exe`** and **`ps5-trophy-viewer.elf`** from [GitHub Releases](https://github.com/ibrahim-452/ps5-trophy-suite/releases), or use the PowerShell & Python CLI tools:

```powershell
# Launch the cross-platform Trophy Sync GUI from source (or double-click PS5-Trophy-Sync-Windows-x64.exe):
py -3 .\desktop-app\ps5_trophy_sync_gui.py

# Or use the CLI directly:
.\tools\ps5-send.ps1 -Ps5Ip 192.168.1.50 -ElfPath .\ps5-trophy-viewer.elf
py -3 .\tools\psn_sync_cli.py export --npsso "<YOUR_NPSSO>" --online-id PlayerOne -o psn-trophies.json --upload-to 192.168.1.50
py -3 .\tools\psn_sync_cli.py cache-icons 192.168.1.50
```

*(To compile `ps5-trophy-viewer.elf` on Windows, run the Linux instructions inside WSL2 Ubuntu.)*

### Linux (Ubuntu / Debian)

```bash
sudo apt-get update && sudo apt-get install -y clang lld llvm sqlite3 libsqlite3-dev libssl-dev curl unzip socat python3
cd ps5-payload
./scripts/setup-deps.sh
make test
make ps5 STRIP_TOOL=llvm-strip

# Send to PS5 elfldr & sync PSN JSON/icons:
socat -t 99999999 - TCP:<PS5_IP>:9021 < dist/ps5-trophy-viewer.elf
python3 ../tools/psn_sync_cli.py export --npsso "<YOUR_NPSSO>" --upload-to <PS5_IP>
python3 ../tools/psn_sync_cli.py cache-icons <PS5_IP>
```

### macOS (Apple Silicon & Intel)

```bash
brew install llvm@22 lld@22 openssl@3 sqlite socat unzip
cd ps5-payload
./scripts/setup-deps.sh
make test
make ps5

# Optional native SwiftUI macOS GUI app (macOS 14+):
cd ../macos-app
swift test
./scripts/build-app.sh
```

Then open `http://<PS5_IP>:5912` on any browser, or select **PS5 Trophy Viewer** in your PS5 **Media** tab (`http://127.0.0.1:5912`).

---

## Testing

- **PS5 Payload Host Tests**: `cd ps5-payload && make test`
- **Cross-Platform Python CLI Tests (Windows/Linux/macOS)**: `python3 tools/test_psn_sync_cli.py`
- **macOS Core Tests**: `cd macos-app && swift test`

---

## Credits

- [`ps5-payload-dev/sdk`](https://github.com/ps5-payload-dev/sdk) & [`pacbrew-repo`](https://github.com/ps5-payload-dev/pacbrew-repo) — PS5 ELF toolchain & static `libcurl`/`OpenSSL`/`sqlite3` libraries
- [`kemalsanli/ps5-shortcut-payload-creator`](https://github.com/kemalsanli/ps5-shortcut-payload-creator) & [`itsPLK/ps5-payload-manager`](https://github.com/itsPLK/ps5-payload-manager) — Media tab `applicationCategoryType: 65536` shortcut registration pattern
- [`DaveGamble/cJSON`](https://github.com/DaveGamble/cJSON) — Lightweight JSON parser/serializer (MIT)
- [`achievements-app/psn-api`](https://github.com/achievements-app/psn-api) — Sony PSN OAuth & Trophy API v1 documentation
