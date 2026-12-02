<div align="center">

# Antigravity Win Tools (`agy-win-tools`)

**Open-source Windows multi-instance & region-unlock utility for Antigravity**  
Zero Dependencies · Visual Settings · Custom App Picker · Ready Out of the Box

[简体中文](./README.md) | [Русский](./README.ru.md) | **English**

</div>

---

## What It Does

A lightweight toolkit for Windows 10/11 — no Python, Node.js, or external runtimes required:

- **Visual Settings UI**: Double-click to configure everything in a clean browser interface—no manual JSON editing.
- **Choose Which App to Launch**: Easily switch between standard Antigravity and your custom proxied Antigravity launcher.
- **Isolated Multi-Instance**: Run your primary account alongside multiple isolated secondary windows without login conflicts.
- **Automatic Region Unlock**: Automatically checks and heals region restrictions after updates, with one-click backup restore.
- **Trilingual**: Full UI and docs in **简体中文 (Default)**, **Русский**, and **English**.

---

## Quick Start

### 1. Download & Extract

Download the latest `agy-win-tools-v*-win.zip` from **Releases** and extract it to any folder (optional checksum verification via `SHA256SUMS.txt`).

### 2. Open Visual Settings

Double-click **`Open-Settings.bat`**:

1. Switch language to **EN** in the top-right bar if desired.
2. Under **Target Application & Launch Mode**, choose `Smart Auto`, `Custom Proxied App`, or `Standard Direct App`, and select a detected app or click **Browse...**.
3. Set your primary window, secondary window count, and profiles folder.
4. Click **Save & Launch Now**, or create a Desktop shortcut for daily one-click launch.

> Opening `ui/index.html` directly enters Offline JSON Mode for importing/exporting config files.

### 3. Daily One-Click Launch

Double-click **`Launch-Multi.bat`** or your Desktop **`Antigravity Multi`** shortcut. Config changes apply immediately without recreating shortcuts.

---

## Project Layout

```text
agy-win-tools/
├── Open-Settings.bat                  # Double-click: open visual settings UI
├── Launch-Multi.bat                   # Double-click: silently launch multi-instance
├── config/
│   ├── antigravity-multi.json         # Runtime config (managed by UI)
│   └── README.md                      # Config examples
├── scripts/
│   ├── Launch-Antigravity-Multi.ps1   # Core multi-instance engine
│   ├── RegionUnlock.ps1               # Standalone region unlock module
│   └── SettingsServer.ps1             # Localhost (127.0.0.1) settings server
├── ui/
│   └── index.html                     # Single-file offline visual UI (zh / ru / en)
├── SECURITY.md                        # Security & privacy policy
├── LICENSE                            # MIT License
├── README.md                          # Chinese docs (default)
├── README.ru.md                       # Russian docs
└── README.en.md                       # English docs
```

---

## Configuration Reference (`config/antigravity-multi.json`)

| Field | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `uiLanguage` | string | `"zh"` | UI language: `zh` / `ru` / `en` |
| `launchMode` | string | `"auto"` | Launch mode: `auto` / `proxy` / `standard` |
| `launchPrimary` | bool | `true` | Launch the default primary window |
| `secondaryCount` | int / null | `1` | Number of isolated secondary windows (`0` = none) |
| `profilePrefix` | string | `"Account"` | Auto-naming prefix for secondary profiles |
| `profileStartIndex` | int | `2` | Starting number for auto-naming (`Account2`, `Account3`...) |
| `secondaryProfiles` | string[] | `[]` | Optional custom profile names |
| `profilesRoot` | string | `""` | Root folder for isolated profiles & logs (empty = `%LOCALAPPDATA%\Antigravity_Profiles`) |
| `customProxyLauncherPath` | string | `""` | Custom proxy launcher or proxied app path (`.lnk` / `.exe` / `.bat`) |
| `customExePath` | string | `""` | Custom `Antigravity.exe` path |
| `expectedProxyPort` | int | `0` | Local proxy port for TCP probe (`0` = auto-detect) |
| `skipProxyPortCheck` | bool | `false` | Skip pre-launch local proxy port check |
| `noCredentialBypass` | bool | `false` | Disable credential isolation (enable only if OAuth callback fails) |
| `autoRegionUnlock` | bool | `true` | Auto-check and heal region unlock before launch |

---

## CLI Usage

Compatible with Windows PowerShell 5.1 and PowerShell 7+:

```powershell
# Create Desktop launch / settings shortcuts
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Launch-Antigravity-Multi.ps1" -CreateShortcut
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Launch-Antigravity-Multi.ps1" -CreateSettingsShortcut

# One-off launch in standard mode (Primary + 2 isolated profiles)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Launch-Antigravity-Multi.ps1" -LaunchMode standard -SecondaryCount 2

# Standalone Region Unlock dry-run / patch / restore
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\RegionUnlock.ps1" -DryRun
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\RegionUnlock.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\RegionUnlock.ps1" -Restore
```

---

## Technical Details & Security

- **Account Isolation**: Each secondary instance gets an isolated `--user-data-dir` and virtualized `USERPROFILE` / `HOME` (with NTFS junctions to `Desktop`, `Documents`, `Downloads`, etc.), shared extensions, and `.gitconfig` / `.ssh/config` passthrough. A Mutex lock prevents duplicate launches on rapid double-clicks.
- **Launch Modes & Proxy Guard**: `auto` prefers a detected proxy launcher and falls back cleanly to standard; `proxy` enforces Fail-Closed proxy DLL and local TCP port checks; `standard` launches `.exe` directly with no proxy warnings.
- **PE x86-64 Region Unlock**: `scripts/RegionUnlock.ps1` parses PE `.text` and Go `.gopclntab` symbols in `language_server.exe` to dynamically locate the `"free-tier"` branch in `authclient.ValidateAndOnboardAccount`, backs up `.hakimi.bak`, and atomically replaces the binary after in-memory and on-disk verification.
- **Local UI Security**: `scripts/SettingsServer.ps1` binds strictly to `127.0.0.1` on an ephemeral port, enforces `Host` header validation and a per-session random `X-Agy-Token`, with zero telemetry or external CDNs. See [SECURITY.md](./SECURITY.md).

---

## Why Antigravity Win Tools? (Comparison with Similar Tools)

Most open-source Google Antigravity utilities on GitHub solve only one piece of the puzzle—an account switcher, a standalone proxy injector, or a standalone region patcher. `agy-win-tools` is purpose-built for **Windows 10/11**, combining **true side-by-side multi-instance isolation, Fail-Closed proxy launcher protection, and update-resilient region unlock** in a single zero-dependency, plain-text script toolkit:

| Capability | Account Switchers & Managers | Standalone Region Patchers | Standalone Proxy Launchers | **Antigravity Win Tools (`agy-win-tools`)** |
| :--- | :---: | :---: | :---: | :---: |
| **True side-by-side multi-window execution** | Mostly single-window swap | No | No | **Yes** (Primary + N isolated secondary windows) |
| **Windows credential & profile isolation** | Swaps credential vault | No | No | **Yes** (`--user-data-dir` + virtual `USERPROFILE` + NTFS Junctions) |
| **Proxy launcher integration + Fail-Closed guard** | Rarely | No | Single-instance only | **Yes** (Auto-detects proxy launcher/DLL/port, or clean direct mode) |
| **Region unlock (`403 Not Eligible`) & auto-heal** | No | Manual re-run after updates | No | **Yes** (Adaptive PE x86-64 patcher, live ON/OFF toggle & `.hakimi.bak` rollback) |
| **Zero dependencies & 100% auditable source** | Compiled desktop apps / runtimes | Often Python / Go binaries | Compiled binaries | **Pure PowerShell + single-file HTML** (no Python/Node.js, no opaque `.exe`) |
| **Local visual settings UI** | Desktop GUI | Usually CLI-only | Config file / CLI | **Yes** (`Open-Settings.bat`, offline-first `127.0.0.1` UI) |

### Frequently Asked Questions (FAQ)

**1. How do I run multiple Google Antigravity accounts side by side on Windows without logout conflicts?**  
Passing only `--user-data-dir` on Windows can still collide on Windows Credential Manager tokens. `agy-win-tools` isolates each secondary instance with its own `--user-data-dir` and virtualized `USERPROFILE` / `HOME` while using NTFS junctions to keep `Desktop`, `Documents`, `Downloads`, shared extensions, `.gitconfig`, and `.ssh/config` intact.

**2. What happens to region unlock (`403 Not Eligible`) after an official Antigravity update?**  
When the **Region Unlock** toggle is enabled, `agy-win-tools` automatically checks `language_server.exe` before launch using dynamic Go `.gopclntab` symbol resolution (no hardcoded offsets), backs up the original binary to `.hakimi.bak`, and re-applies the patch automatically. Flipping the toggle OFF restores the original binary immediately.

**3. Does it work with `antigravity-proxy` or custom SOCKS5/HTTP proxy launchers?**  
Yes. `Smart Auto` mode detects Start Menu and Desktop proxy shortcuts automatically, or you can pick any custom `.lnk`, `.exe`, or `.bat` path in the settings UI. In proxy mode, Fail-Closed checks verify proxy DLL presence and local TCP port reachability before launching secondary instances.

**4. Is `agy-win-tools` safe and offline?**  
Yes. Every file is plain-text PowerShell or local HTML with zero compiled binaries, zero external CDNs, and zero telemetry. The local settings server binds strictly to `127.0.0.1` with a per-session random `X-Agy-Token`.

---

## License & Attribution

- Licensed under the **MIT License** ([LICENSE](./LICENSE)).
- The PE x86-64 Go `.gopclntab` symbol scanner and adaptive branch-patching algorithm in `scripts/RegionUnlock.ps1` are adapted from [cli117/antigravity-hakimi](https://github.com/cli117/antigravity-hakimi) (MIT License).
