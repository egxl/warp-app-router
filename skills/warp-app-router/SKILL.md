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
- Reuses existing profiles and Scheduled Tasks that run `wireproxy.exe` directly or call `start-warp-hidden.vbs`. Pass `-Force` to update the existing task's action and settings in place and regenerate `wireproxy.conf`.
- Downloads `wgcf.exe` / `wireproxy.exe`, registers a free WARP profile, writes `wireproxy.conf`, and registers `UserWarpProxy` (`RunLevel Limited`, `AtLogOn`) only when missing.
- Deploys `common.ps1`, `launch-app.ps1`, `launch-app.vbs`, `start-warp-hidden.vbs`, and `probe-warp-endpoints.ps1` into `%LOCALAPPDATA%\warp-proxy`. New and updated tasks use the hidden launcher and an unlimited task runtime.
- When the first readiness check fails, runs `probe-warp-endpoints.ps1 -Apply`. Use `-NoAutoProbe` to skip this step.

Run `probe-warp-endpoints.ps1` on its own to report which UDP endpoints respond using temporary loopback ports 40100–40102. Pass `-Endpoints` with a list of `host:port` candidates and `-TimeoutSeconds` to change the six-second budget per candidate. `-Apply` selects the first ready endpoint, updates `wireproxy.conf`, restarts wireproxy, and checks the live `/readyz`.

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
Always creates `%LOCALAPPDATA%\warp-proxy\bin\<name>.cmd` and adds `bin` to User `PATH` unless `-SkipPathUpdate` is set. Generates `<name>.ps1` under an effective policy of `Bypass`, `Unrestricted`, or `RemoteSigned`, or when `-IncludePs1` is passed. If PowerShell resolves the script first and blocks it, invoke `<name>.cmd` explicitly.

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

Use `-ShowMetrics` to print WireGuard counters and handshake time even when the tunnel is ready. Use `-TestDomain <domain>` to compare Windows DNS, WARP-proxied Cloudflare DoH, and direct and proxied HTTPS. Use `-App <id>` to inspect the manifest, wrapper files, live TCP connections, and Electron binary markers.

1. Run [check-warp-proxy.ps1](./scripts/check-warp-proxy.ps1) and confirm:
   - `http://127.0.0.1:40002/readyz` returns `200 OK`
   - `cloudflare.com/cdn-cgi/trace` via `127.0.0.1:40001` reports `warp=on` (or `warp=plus`)
   - `manifest.json` lists `<id>`
2. For GUI apps, verify the patched `.lnk` points to `wscript.exe` with `launch-app.vbs <id>` and keeps the original icon.
3. For CLI shims, test in a fresh shell (or via full path to `%LOCALAPPDATA%\warp-proxy\bin\<cmd>.cmd`) with a bounded timeout.

## Browser OAuth and Login Handoff

- `configure-browser-warp.ps1 -Firefox -Mode DoH` enables Cloudflare DNS in Firefox. `-Mode Proxy` routes Firefox HTTP(S) via the WARP proxy. Use `-ProfilePath` to choose a profile explicitly, then restart Firefox.
- `configure-browser-warp.ps1 -CheckChrome` reports Windows Chrome policy and points to `chrome://settings/security`.
- `configure-browser-warp.ps1 -TempUserProxy -WaitForEnter` enables the current user's Windows proxy while you finish signing in. Use `-DurationSeconds <n>` for a timed window or `-RestoreUserProxy` to restore a saved proxy manually. The temporary proxy requires a ready WARP tunnel.

## Rollback / Unwrap

Restore original `.lnk` shortcuts, delete CLI shims, revert `settings.json` proxy keys, and remove `<id>` from `manifest.json`:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\unwrap-app.ps1" -Name "<id>"
```

Use `unwrap-app.ps1 -Name firefox` to remove the managed `user.js` block or `unwrap-app.ps1 -Name user-proxy` to restore saved Windows proxy settings. For login stalls, Electron main-process requests, the Scheduled Task timeout, and shim precedence, see [references/troubleshooting.md](./references/troubleshooting.md).
