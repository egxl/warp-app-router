# warp-app-router

Route Windows GUI apps, Electron/Chromium apps, VS Code-fork IDEs, and CLI binaries through a non-admin user-space Cloudflare WARP proxy (`127.0.0.1:40001`) and `1.1.1.1` DNS, packaged as a reusable Antigravity skill and standalone PowerShell toolkit.

## Prerequisites

- Windows 10 or Windows 11 (x64)
- PowerShell 5.1+ (`powershell.exe`)
- **No administrator privileges required** — uses `wgcf` + `wireproxy` in `%LOCALAPPDATA%\warp-proxy` with a user-level Scheduled Task (`RunLevel Limited`).

## Quick Start

Install the skill globally for Antigravity:

```powershell
.\install.ps1
```

This copies `skills/warp-app-router/` into `%USERPROFILE%\.gemini\config\skills\warp-app-router` and validates all `.ps1` scripts. Once installed, you can prompt Antigravity directly:

> "Route `<AppName>` through Cloudflare WARP"
> "Unwrap `<AppName>` from WARP"

## Direct PowerShell Usage

Run from `skills\warp-app-router\scripts` (or `%USERPROFILE%\.gemini\config\skills\warp-app-router\scripts`):

```powershell
# 1. Bootstrap (or reuse existing) user-space WARP daemon in %LOCALAPPDATA%\warp-proxy
.\setup-warp-proxy.ps1

# 2. Wrap an Electron / Chromium GUI app (shortcuts + --proxy-server + env vars)
.\wrap-gui-app.ps1 -Name "myapp" -ExePath "$env:LOCALAPPDATA\Programs\MyApp\MyApp.exe" -Electron

# 3. Wrap a generic GUI app (env vars only)
.\wrap-gui-app.ps1 -Name "otherapp" -ExePath "C:\Path\To\App.exe"

# 4. Wrap a CLI binary (creates .cmd + .ps1 shims in %LOCALAPPDATA%\warp-proxy\bin on User PATH)
.\wrap-cli.ps1 -Name "mycli" -ExePath "C:\Path\To\mycli.exe"

# 5. Configure a VS Code or fork IDE settings.json
.\configure-vscode-proxy.ps1 -Name "antigravity-ide" -SettingsPath "$env:APPDATA\Antigravity IDE\User\settings.json"

# 6. Check WARP tunnel health and wrapped apps
.\check-warp-proxy.ps1

# 7. Cleanly restore shortcuts, remove CLI shims, and revert settings.json
.\unwrap-app.ps1 -Name "myapp"
```

## Runtime & Secrets Isolation

All binaries (`wgcf.exe`, `wireproxy.exe`), WireGuard/WARP credentials (`wgcf-account.toml`, `wgcf-profile.conf`, `wireproxy.conf`), and the local wrap registry (`manifest.json`) live strictly in `%LOCALAPPDATA%\warp-proxy` and are ignored by `.gitignore`.

If you already have a working `%LOCALAPPDATA%\warp-proxy` setup and Scheduled Task (for example `DJStudioWarpProxy` or `AntigravityWarpProxy`), `setup-warp-proxy.ps1` detects and reuses them without overwriting your existing configuration or custom launcher scripts.
