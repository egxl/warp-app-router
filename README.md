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

# 4. Wrap a CLI binary (.cmd and, when execution policy permits, .ps1)
.\wrap-cli.ps1 -Name "mycli" -ExePath "C:\Path\To\mycli.exe"

# 5. Configure a VS Code or fork IDE settings.json
.\configure-vscode-proxy.ps1 -Name "antigravity-ide" -SettingsPath "$env:APPDATA\Antigravity IDE\User\settings.json"

# 6. Check tunnel metrics, DNS/HTTPS, and one wrapped app
.\check-warp-proxy.ps1 -ShowMetrics -TestDomain "example.com" -App "myapp"

# 7. Cleanly restore shortcuts, remove CLI shims, and revert settings.json
.\unwrap-app.ps1 -Name "myapp"
```

### UDP endpoint failover

Setup automatically tries alternate Cloudflare UDP endpoints when the initial readiness check fails. Pass `-NoAutoProbe` to skip automatic failover.

```powershell
.\probe-warp-endpoints.ps1
.\probe-warp-endpoints.ps1 -Endpoints "162.159.192.1:500","162.159.193.1:4500" -TimeoutSeconds 10 -Apply
```

The default timeout is six seconds per candidate. A report-only probe leaves the live configuration file alone. `-Apply` uses the first ready endpoint, restarts wireproxy, and verifies the live `/readyz` returns 200.

### Browser login handoff

Use Firefox DoH when the login page has a DNS problem, or Firefox Proxy mode when the browser needs WARP for HTTPS. Use `-ProfilePath` to select a specific Firefox profile. For Chrome, `-CheckChrome` reports Windows Secure DNS and proxy policy and prints where to check the browser settings.

```powershell
.\configure-browser-warp.ps1 -Firefox -Mode DoH
.\configure-browser-warp.ps1 -Firefox -Mode Proxy
.\configure-browser-warp.ps1 -CheckChrome
.\configure-browser-warp.ps1 -TempUserProxy -WaitForEnter
.\configure-browser-warp.ps1 -RestoreUserProxy
.\unwrap-app.ps1 -Name firefox
.\unwrap-app.ps1 -Name user-proxy
```

`-TempUserProxy` requires a ready WARP tunnel and affects apps that honor the current user's Windows proxy settings. Use `-DurationSeconds <n>` or `-WaitForEnter` for automatic restoration. With neither, restore it manually after signing in.

### Troubleshooting

See the [troubleshooting guide](skills/warp-app-router/references/troubleshooting.md) for OAuth callback stalls, Electron fuses and Node main-process `fetch()`, Task Scheduler's 72-hour default and the hidden VBS launcher, and why PowerShell can select a blocked `.ps1` shim ahead of `.cmd`. Run `<name>.cmd` explicitly if the intended shell blocks scripts. `-IncludePs1` forces shim generation and `-SkipPathUpdate` skips the User PATH edit.

## Runtime & Secrets Isolation

All binaries (`wgcf.exe`, `wireproxy.exe`), WireGuard/WARP credentials (`wgcf-account.toml`, `wgcf-profile.conf`, `wireproxy.conf`), and the local wrap registry (`manifest.json`) live strictly in `%LOCALAPPDATA%\warp-proxy` and are ignored by `.gitignore`.

If you already have a working `%LOCALAPPDATA%\warp-proxy` setup and Scheduled Task (for example `DJStudioWarpProxy` or `AntigravityWarpProxy`), `setup-warp-proxy.ps1` detects and reuses them. Automatic failover can update the endpoint if the existing tunnel fails its readiness check.

New tasks use the hidden `start-warp-hidden.vbs` launcher and an unlimited execution time. `-Force` updates the existing task's action and settings in place and regenerates `wireproxy.conf`.

### Isolated Windows PowerShell 5.1 tests

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\tests\test-warp-app-router.ps1"
```

The suite sets a temporary `WARP_APP_ROUTER_DIR` for the manifest and runtime files and exercises wrapper files without changing User PATH, Windows proxy settings, the Scheduled Task, or the live proxy directory.
