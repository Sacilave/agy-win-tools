# Security Policy / 安全策略 / Политика безопасности

## Local-Only Design

`agy-win-tools` is designed to operate 100% locally on Windows:

- **Zero Telemetry & Zero Network Calls**: No analytics, crash reporting, update checks, or external CDN assets are loaded or contacted.
- **Hardened Local Settings Server (`scripts/SettingsServer.ps1`)**:
  - Binds strictly to `127.0.0.1` on an ephemeral free port (never `0.0.0.0`).
  - Enforces strict `Host` header allowlisting (`127.0.0.1:<port>` / `localhost:<port>`) to prevent DNS rebinding attacks.
  - Generates a 192-bit cryptographically random session token per run (`RandomNumberGenerator`) and requires it via `X-Agy-Token` on all `/api/*` endpoints to prevent cross-origin CSRF.
  - Automatically shuts down after 30 minutes of inactivity.
- **Fail-Closed Proxy Guard**: In `proxy` mode (and in `auto` mode when a proxy launcher is active), the launcher verifies proxy DLL presence and local proxy TCP reachability before launching secondary instances.
- **Safe Binary Patching (`scripts/RegionUnlock.ps1`)**: Performs in-memory verification, atomic `.hakimi.bak` backup creation, on-disk staging verification, and skips locked binaries rather than force-terminating running processes.

## Reporting a Vulnerability

If you discover a security issue in `agy-win-tools`, please open a GitHub Security Advisory (private vulnerability report) on the repository rather than posting exploit details publicly.
