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

## 4. Alternate WARP UDP Endpoints / Ports
If UDP port `2408` is blocked or throttled on a network, test alternate Cloudflare WARP ports by updating `Endpoint` in `%LOCALAPPDATA%\warp-proxy\wireproxy.conf` (or passing `-Endpoint` on initial setup):
- `162.159.192.1:2408` (default)
- `162.159.192.1:500`
- `162.159.192.1:4500`
- `162.159.192.1:1701`

After editing `wireproxy.conf`, restart the scheduled task and re-run `scripts/check-warp-proxy.ps1`.

## 5. PowerShell 5.1 Stdin Hangs in Wrappers
In non-interactive `cmd.exe` or `wscript.exe` calls, `powershell.exe -File ...` can block waiting on stdin if stdin is an open pipe. All `.vbs` and `.cmd` wrappers pass `-InputFormat None` to `powershell.exe`.

For CLI shims (`wrap-cli.ps1`), the `.cmd` wrapper calls `ensure-warp-proxy.ps1` with `-InputFormat None`, sets `HTTP_PROXY`/`HTTPS_PROXY`/`NO_PROXY`, and then invokes the target `.exe` directly so interactive stdin/TTY passes straight to the CLI.

## 6. Direct-Launch Fallback
If WireGuard UDP is completely blocked on a restricted corporate/public network, `ensure-warp-proxy.ps1` returns exit code `1` after 7 seconds and `launch-app.ps1` / `<cli>.cmd` launches the app normally without proxy variables or `--proxy-server` flags.

## 7. Coexistence with Existing Custom Scripts
`setup-warp-proxy.ps1` detects any existing Scheduled Task whose action invokes `wireproxy.exe` (e.g., `DJStudioWarpProxy`, `AntigravityWarpProxy`, `UserWarpProxy`) and preserves existing `wgcf-account.toml`, `wgcf-profile.conf`, `wireproxy.conf`, and custom `launch-*.ps1` files. Use `-Force` only when you intentionally want to overwrite `ensure-warp-proxy.ps1`, `check-warp-proxy.ps1`, or `wireproxy.conf`.
