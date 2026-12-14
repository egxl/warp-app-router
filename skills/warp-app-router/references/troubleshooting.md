# Troubleshooting & Design Notes

## 1. Why `ALL_PROXY=socks5://...` Is Omitted
Many Go, gRPC, HTTP/2, and Node.js clients mishandle `ALL_PROXY=socks5://127.0.0.1:40000` (failing TLS/ALPN negotiation or hanging on DNS). Setting only `HTTP_PROXY`, `HTTPS_PROXY`, and `NO_PROXY` against `wireproxy`'s HTTP CONNECT listener (`127.0.0.1:40001`) works reliably across Chromium, Node, Go, Rust, and `curl`.

## 2. Why `/readyz` (`200 OK`) Is Checked Instead of Port `40001`
`wireproxy` binds TCP `127.0.0.1:40001` even when the underlying WireGuard UDP tunnel has stalled (`rx_bytes = 0`). `wireproxy.conf` configures:
- `CheckAlive = 1.1.1.1`
- `CheckAliveInterval = 5`
- `-i 127.0.0.1:40002`

`http://127.0.0.1:40002/readyz` returns `200 OK` only when traffic actually reaches `1.1.1.1` through the WARP tunnel (`503` otherwise). Checking `/readyz` prevents launchers from routing apps into a dead tunnel.

## 3. Electron & Node 22+ Proxy Flags
Modern Electron + Node runtimes may ignore `HTTP_PROXY`/`HTTPS_PROXY` in the main or utility Node processes unless explicitly opted in. When `-Electron` is enabled, `launch-app.ps1` sets:
- `NODE_USE_ENV_PROXY=1`
- `--use-env-proxy`
- `--proxy-server=http://127.0.0.1:40001`
- `--proxy-bypass-list=<-loopback>`

Electron's `net.fetch()` uses Chromium networking. A main-process call to Node's global `fetch()` uses the bundled Node runtime, whose proxy support depends on its version and how the app initializes networking. Run `check-warp-proxy.ps1 -App <id>` to compare observed connections to `127.0.0.1:40001` with direct non-loopback connections. The binary scan reports the Electron fuse sentinel (`dL7pKG`), `NODE_USE_ENV_PROXY`, and `setupHttpProxy` as clues. Marker presence alone cannot establish fuse state or prove a request used WARP. [Electron networking API](https://www.electronjs.org/docs/latest/api/net#netfetchinput-init) · [Electron fuse documentation](https://www.electronjs.org/docs/latest/tutorial/fuses)

## 4. Alternate WARP UDP Endpoints / Ports
If UDP port `2408` is blocked or throttled, `probe-warp-endpoints.ps1` tests ports 2408, 500, 4500, and 1701 on `162.159.192.1` and `162.159.193.1`. It uses temporary config files and loopback ports 40100, 40101, and 40102.

```powershell
.\probe-warp-endpoints.ps1 -Endpoints "162.159.192.1:500","162.159.193.1:4500" -TimeoutSeconds 10
.\probe-warp-endpoints.ps1 -Apply
```

The default timeout is six seconds per endpoint. The probe expects one inline WireGuard `Endpoint`; it can build a config from `wgcf-profile.conf` when `wireproxy.conf` is missing. `-Apply` stops at the first ready endpoint, restarts the live proxy with it, and verifies that port 40002 returns 200 on `/readyz`. Setup runs this fallback after its initial readiness check fails unless you pass `-NoAutoProbe`. Use `check-warp-proxy.ps1 -ShowMetrics` to see `tx_bytes`, `rx_bytes`, and `last_handshake_time_sec` even when the tunnel is ready.

## 5. PowerShell 5.1 Stdin Hangs in Wrappers
In non-interactive `cmd.exe` or `wscript.exe` calls, `powershell.exe -File ...` can block waiting on stdin if stdin is an open pipe. All `.vbs` and `.cmd` wrappers pass `-InputFormat None` to `powershell.exe`.

For CLI shims (`wrap-cli.ps1`), the `.cmd` wrapper calls `ensure-warp-proxy.ps1` with `-InputFormat None`, sets `HTTP_PROXY`/`HTTPS_PROXY`/`NO_PROXY`, and then invokes the target `.exe` directly so interactive stdin/TTY passes straight to the CLI.

## 6. Direct-Launch Fallback
If WireGuard UDP is completely blocked on a restricted corporate/public network, `ensure-warp-proxy.ps1` returns exit code `1` after 7 seconds and `launch-app.ps1` / `<cli>.cmd` launches the app normally without proxy variables or `--proxy-server` flags.

## 7. Coexistence with Existing Custom Scripts
`setup-warp-proxy.ps1` recognizes tasks that invoke `wireproxy.exe` or `start-warp-hidden.vbs`. It reuses an existing task as-is by default. `-Force` overwrites `ensure-warp-proxy.ps1` and `check-warp-proxy.ps1`, rebuilds `wireproxy.conf`, and updates the existing task action and settings under its current name.

## 8. Browser OAuth and Login Handoff Stalls

If an app opens the sign-in page in your normal browser, the browser can take a different network route. Run `check-warp-proxy.ps1 -TestDomain <login-host>` to compare system DNS and proxied Cloudflare DoH, then check direct and proxied HTTPS. Different A records combined with a failed direct request and a successful proxied request are a sign of possible DNS filtering.

- `configure-browser-warp.ps1 -Firefox -Mode DoH` writes Firefox DNS preferences. Use `-Mode Proxy` when the browser itself needs WARP for HTTPS. Pass `-ProfilePath` for the profile shown in `about:profiles`, restart Firefox, and retry the sign-in. Keep the loopback exclusions for localhost callbacks.
- `configure-browser-warp.ps1 -CheckChrome` reports Secure DNS and proxy policies from the Windows registry. Check `chrome://settings/security` to enable Secure DNS when available and `chrome://policy` for effective managed settings.
- `configure-browser-warp.ps1 -TempUserProxy -WaitForEnter` temporarily sets the current user's Windows proxy while you finish the login. `-DurationSeconds <n>` restores it after a timer. With neither option, use `-RestoreUserProxy` or `unwrap-app.ps1 -Name user-proxy` to restore it manually. These commands affect apps that use Windows user proxy settings.
- `unwrap-app.ps1 -Name firefox` removes the managed `user.js` block. If Firefox already loaded those preferences, reset the affected `network.trr.*` or `network.proxy.*` values in `about:config` or restore them through Firefox settings.

## 9. Scheduled Task Stops After 72 Hours or Opens a Console

Windows Task Scheduler defaults to a 72-hour execution limit. New tasks and tasks updated with `setup-warp-proxy.ps1 -Force` set an unlimited runtime, configure three restart attempts a minute apart, allow battery operation, and ignore duplicate task invocations while the task is running. The action uses `wscript.exe` and `start-warp-hidden.vbs` to launch wireproxy without a visible console. The VBS launcher exits after starting wireproxy, so the scheduled task's restart policy covers the launcher. `ensure-warp-proxy.ps1` checks and recovers the daemon when called. [Microsoft Task Scheduler execution time limit](https://learn.microsoft.com/en-us/windows/win32/taskschd/tasksettings-executiontimelimit)

## 10. PowerShell Selects a Blocked CLI Shim

PowerShell can pick `<name>.ps1` ahead of `<name>.cmd` for a bare command. Use `Get-Command <name> -All` to see the resolution order and `Get-ExecutionPolicy` in the target shell to check the effective policy. Run `<name>.cmd` explicitly when scripts are blocked.

The wrapper always creates `.cmd`. Under `Restricted` or `AllSigned`, wrapping again removes a stale `.ps1` shim unless `-IncludePs1` is passed. That switch changes what gets generated. If you generate the wrapper from a `-ExecutionPolicy Bypass` session, that session's policy permits the `.ps1` shim even when your normal shell has a stricter policy. Use `-SkipPathUpdate` to manage PATH yourself or invoke the shim by full path.
