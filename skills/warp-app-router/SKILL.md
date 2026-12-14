---
name: warp-app-router
description: Route Windows GUI apps, Electron/Chromium apps, VS Code forks, and CLI binaries through a non-admin user-space Cloudflare WARP proxy and 1.1.1.1 DNS, or unwrap them cleanly. Use when the user asks to route an app through WARP or 1.1.1.1 without admin rights, fix blocked/geo-restricted app traffic via Cloudflare WARP, or remove WARP proxy wrapping from an app.
---

# Warp App Router (Windows Non-Admin)

Route individual Windows apps and CLIs through a shared user-space Cloudflare WARP HTTP proxy (`127.0.0.1:40001`) backed by `wgcf` + `wireproxy` (`CheckAlive = 1.1.1.1`, `127.0.0.1:40002/readyz`) without administrator rights.

All runtime binaries, WireGuard keys, and the wrap registry (`manifest.json`) stay in `%LOCALAPPDATA%\warp-proxy`. Every wrapped app falls back to direct launch if WARP is unreachable so apps never break offline.

## Step 0: Check Environment & Current WARP State

1. Confirm the host is Windows (non-admin accounts are fully supported).
2. If `%LOCALAPPDATA%\warp-proxy` already exists, inspect current state before making changes:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\check-warp-proxy.ps1"
```

## Step 1: Bootstrap or Reuse Shared WARP Proxy

Run the idempotent setup script:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\setup-warp-proxy.ps1"
```

What this does:
- Reuses any existing `wgcf-account.toml`, `wgcf-profile.conf`, `wireproxy.conf`, and any existing Scheduled Task running `wireproxy.exe` (such as `DJStudioWarpProxy` or `UserWarpProxy`).
- Downloads `wgcf.exe` / `wireproxy.exe`, registers a free WARP profile, writes `wireproxy.conf`, and registers `UserWarpProxy` (`RunLevel Limited`, `AtLogOn`) only when missing.
- Deploys `common.ps1`, `launch-app.ps1`, and `launch-app.vbs` into `%LOCALAPPDATA%\warp-proxy` (preserving existing custom launchers).

## Step 2: Wrap Target App

Choose the wrapper matching the app type. Use a short lowercase `-Name` identifier (e.g., `obsidian`, `spotify`, `agy`).

### Electron / Chromium GUI App
Sets `HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY`, `NODE_USE_ENV_PROXY=1`, and passes `--use-env-proxy --proxy-server=http://127.0.0.1:40001 --proxy-bypass-list=<-loopback>`:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\wrap-gui-app.ps1" `
  -Name "<id>" -ExePath "<full-path-to-exe>" -Electron
```

### Generic GUI App
Sets `HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY` without Chromium-specific flags:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\wrap-gui-app.ps1" `
  -Name "<id>" -ExePath "<full-path-to-exe>"
```

Optional flags for `wrap-gui-app.ps1`:
- `-ShortcutFilter "<pattern>"` when `.lnk` names do not contain `<id>`
- `-WorkingDirectory "<dir>"` to override the exe parent folder
- `-CreateShortcut` to create a Desktop `.lnk` if none exists
- `-ExtraArgs "--flag1","--flag2"` to append app-specific startup arguments

### CLI Binary
Creates `%LOCALAPPDATA%\warp-proxy\bin\<name>.cmd` and `<name>.ps1`, ensures `bin` is on User `PATH`, and launches the `.exe` directly after checking `/readyz` so stdin/TTY passes through untouched:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\wrap-cli.ps1" `
  -Name "<cmd>" -ExePath "<full-path-to-exe>"
```

### VS Code or Fork IDE
Backs up prior proxy settings in `manifest.json` and writes `"http.proxy": "http://127.0.0.1:40001"` + `"http.proxySupport": "on"` to `settings.json`:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\configure-vscode-proxy.ps1" `
  -Name "<id>" -SettingsPath "$env:APPDATA\<App>\User\settings.json"
```

## Step 3: Verify

1. Run [check-warp-proxy.ps1](./scripts/check-warp-proxy.ps1) and confirm:
   - `http://127.0.0.1:40002/readyz` returns `200 OK`
   - `cloudflare.com/cdn-cgi/trace` via `127.0.0.1:40001` reports `warp=on` (or `warp=plus`)
   - `manifest.json` lists `<id>`
2. For GUI apps, verify the patched `.lnk` points to `wscript.exe` with `launch-app.vbs <id>` and keeps the original icon.
3. For CLI shims, test in a fresh shell (or via full path to `%LOCALAPPDATA%\warp-proxy\bin\<cmd>.cmd`) with a bounded timeout.

## Rollback / Unwrap

Restore original `.lnk` shortcuts, delete CLI shims, revert `settings.json` proxy keys, and remove `<id>` from `manifest.json`:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\unwrap-app.ps1" -Name "<id>"
```

For failure modes (UDP 2408 throttling, `ALL_PROXY` gRPC hangs, PowerShell stdin blocks), see [references/troubleshooting.md](./references/troubleshooting.md).
