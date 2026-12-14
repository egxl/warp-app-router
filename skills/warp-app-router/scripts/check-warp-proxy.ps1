param(
  [string]$TestDomain,
  [string]$App,
  [switch]$ShowMetrics
)

. (Join-Path $PSScriptRoot "common.ps1")

Write-Output "=== Scheduled Task ==="
$task = Find-WarpScheduledTask
if ($task) {
  $task | Select-Object TaskName, State | Format-Table -AutoSize
} else {
  Write-Output "No wireproxy Scheduled Task found."
}

Write-Output "=== Process ==="
$proc = Get-Process wireproxy -ErrorAction SilentlyContinue
if ($proc) {
  $proc | Select-Object Id, ProcessName, StartTime | Format-Table -AutoSize
} else {
  Write-Output "wireproxy is not running."
}

Write-Output "=== Readyz (1.1.1.1 via WARP) ==="
$ready = Test-WarpReadyz
if ($ready) {
  Write-Output "http://127.0.0.1:40002/readyz returned 200 OK."
} else {
  Write-Warning "http://127.0.0.1:40002/readyz did not return 200 OK."
}
if (-not $ready -or $ShowMetrics) {
  Write-Output "=== WireGuard Metrics ==="
  $metrics = Get-WarpMetrics
  if ($metrics.ok) {
    $fields = [ordered]@{ tx_bytes = $metrics.txBytes; rx_bytes = $metrics.rxBytes; last_handshake_time_sec = $metrics.lastHandshake }
    foreach ($name in $fields.Keys) {
      $value = if ($null -ne $fields[$name]) { $fields[$name] } else { "unavailable" }
      Write-Output "$name=$value"
    }
  } else {
    Write-Warning "Could not read wireproxy /metrics."
  }
}
Write-Output ""

$proxyArgs = @("--proxy", "http://127.0.0.1:40001", "--noproxy", '""')
Write-Output "=== WARP Trace via HTTP Proxy (127.0.0.1:40001) ==="
curl.exe -q -sS --max-time 8 @proxyArgs https://www.cloudflare.com/cdn-cgi/trace | Select-String "^(ip|colo|loc|warp)="

Write-Output "=== 1.1.1.1 DoH via Proxy ==="
curl.exe -q -sS --max-time 8 @proxyArgs -H "accept: application/dns-json" "https://1.1.1.1/dns-query?name=cloudflare.com&type=A"
Write-Output ""

if ($TestDomain) {
  if ([Uri]::CheckHostName($TestDomain) -ne [UriHostNameType]::Dns) { throw "Pass a DNS hostname to -TestDomain." }
  Write-Output "=== DNS and HTTPS for $TestDomain ==="
  $localIps = @(Resolve-DnsName -Name $TestDomain -Type A -QuickTimeout -ErrorAction SilentlyContinue |
    Where-Object { $_.Type -eq "A" } | Select-Object -ExpandProperty IPAddress | Sort-Object -Unique)
  $query = "https://1.1.1.1/dns-query?name=$([Uri]::EscapeDataString($TestDomain))&type=A"
  $dohRaw = curl.exe -q -fsS --max-time 8 @proxyArgs -H "accept: application/dns-json" $query
  $dohIps = @()
  if ($LASTEXITCODE -eq 0 -and $dohRaw) {
    try {
      $dohAnswer = ($dohRaw -join "`n") | ConvertFrom-Json -ErrorAction Stop
      $dohIps = @($dohAnswer.Answer | Where-Object { $_.type -eq 1 } | Select-Object -ExpandProperty data | Sort-Object -Unique)
      Write-Output "Cloudflare DoH DNS response code: $($dohAnswer.Status)"
    } catch {
      Write-Warning "Cloudflare DoH returned invalid JSON."
    }
  }
  $localText = if ($localIps.Count) { $localIps -join ", " } else { "no A records" }
  $dohText = if ($dohIps.Count) { $dohIps -join ", " } else { "no A records" }
  Write-Output "System DNS: $localText"
  Write-Output "WARP-proxied DoH: $dohText"

  $httpsUrl = "https://$TestDomain/"
  $directStatus = curl.exe -q -sS --max-time 8 --noproxy "*" -o NUL -w "%{http_code}" $httpsUrl
  $directExit = $LASTEXITCODE
  $proxyStatus = curl.exe -q -sS --max-time 8 @proxyArgs -o NUL -w "%{http_code}" $httpsUrl
  $proxyExit = $LASTEXITCODE
  Write-Output "Direct HTTPS: $directStatus (curl exit $directExit)"
  Write-Output "WARP-proxied HTTPS: $proxyStatus (curl exit $proxyExit)"
  $directWorks = $directExit -eq 0 -and $directStatus -match '^[23][0-9]{2}$'
  $proxyWorks = $proxyExit -eq 0 -and $proxyStatus -match '^[23][0-9]{2}$'
  if ($dohIps.Count -gt 0 -and $localText -ne $dohText -and -not $directWorks -and $proxyWorks) {
    Write-Warning "Likely DNS filtering: local and DoH answers differ, direct HTTPS failed, and proxied HTTPS succeeded."
  }
  Write-Output ""
}

Write-Output "=== Wrapped Apps (manifest.json) ==="
$manifest = Read-WarpManifest
$apps = $manifest["apps"]
if ($apps.Count -eq 0) {
  Write-Output "No apps recorded in $(Get-WarpManifestPath)."
} else {
  foreach ($name in ($apps.Keys | Sort-Object)) {
    $e = $apps[$name]
    $scCount = if ($e.ContainsKey("shortcuts") -and $e["shortcuts"]) { @($e["shortcuts"]).Count } else { 0 }
    $hasCli = [bool]($e.ContainsKey("cli") -and $e["cli"])
    $hasVs = [bool]($e.ContainsKey("vscode") -and $e["vscode"])
    Write-Output ("- {0}: exe={1} electron={2} shortcuts={3} cli={4} vscode={5}" -f $name, $e["exe"], $e["electron"], $scCount, $hasCli, $hasVs)
  }
}

if ($App) {
  Write-Output "=== App Diagnostics for $App ==="
  $entry = $apps[$App]
  if (-not $entry) {
    Write-Warning "No manifest entry for '$App'."
    return
  }

  if ($entry.shortcuts) {
    $shell = New-Object -ComObject WScript.Shell
    foreach ($backup in $entry.shortcuts) {
      $path = [string]$backup.path
      if (-not $path) { continue }
      if (Test-Path -LiteralPath $path -PathType Leaf) {
        $link = $shell.CreateShortcut($path)
        Write-Output "Shortcut $path -> $($link.TargetPath) $($link.Arguments)"
      } else {
        Write-Warning "Missing shortcut: $path"
      }
    }
  }
  if ($entry.cli) {
    foreach ($key in @("cmdPath", "ps1Path")) {
      $path = [string]$entry.cli[$key]
      if ($path) { Write-Output "CLI shim $path (exists: $(Test-Path -LiteralPath $path -PathType Leaf))" }
    }
  }
  if ($entry.vscode.settingsPath) {
    $path = [string]$entry.vscode.settingsPath
    if (Test-Path -LiteralPath $path -PathType Leaf) {
      Write-Output "VS Code settings: $path"
      Select-String -LiteralPath $path -Pattern '^\s*"http\.proxy(?:Support)?"\s*:' | ForEach-Object { $_.Line.Trim() }
    } else {
      Write-Warning "Missing VS Code settings: $path"
    }
  }
  if ($entry.browser) {
    $path = Join-Path $entry.browser.profilePath "user.js"
    Write-Output "Firefox $($entry.browser.mode) preferences: $path (exists: $(Test-Path -LiteralPath $path -PathType Leaf))"
  }
  if ($entry.userProxy) { Write-Output "The manifest contains a Windows user proxy backup." }

  $exe = if ($entry.exe) { $entry.exe } else { $entry.cli.exe }
  if (-not $exe) { return }
  $exeName = [IO.Path]::GetFileNameWithoutExtension($exe)
  $processes = @(Get-Process -Name $exeName -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -eq $exeName })
  if ($processes.Count -eq 0) { Write-Output "No running processes named '$exeName'." }
  $routes = foreach ($process in $processes) {
    $connections = Get-NetTCPConnection -OwningProcess $process.Id -State Established -ErrorAction SilentlyContinue -ErrorVariable tcpErrors
    if ($tcpErrors | Where-Object { $_.CategoryInfo.Category -ne "ObjectNotFound" }) {
      Write-Warning "Could not inspect TCP connections for PID $($process.Id)."
    }
    foreach ($connection in $connections) {
      $remote = [Net.IPAddress]::Parse($connection.RemoteAddress)
      if ($remote.IsIPv4MappedToIPv6) { $remote = $remote.MapToIPv4() }
      $route = if ($remote.Equals([Net.IPAddress]::Loopback) -and $connection.RemotePort -eq 40001) {
        "WARP HTTP proxy"
      } elseif (-not [Net.IPAddress]::IsLoopback($remote)) {
        "Direct (non-loopback)"
      }
      if ($route) {
        [pscustomobject]@{ ProcessId = $process.Id; RemoteAddress = $remote; RemotePort = $connection.RemotePort; Route = $route }
      }
    }
  }
  if ($routes) {
    $routes | Format-Table -AutoSize
  } elseif ($processes.Count -gt 0) {
    Write-Output "No established WARP HTTP proxy or non-loopback TCP connections observed."
  }

  if ($entry.electron -eq $true) {
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) {
      Write-Warning "Missing Electron executable: $exe"
      return
    }
    $markers = [ordered]@{ dL7pKG = $false; NODE_USE_ENV_PROXY = $false; setupHttpProxy = $false }
    try {
      $stream = [IO.File]::Open($exe, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
      try {
        $buffer = New-Object byte[] 65536
        $tail = ""
        while (($read = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
          $chunk = $tail + [Text.Encoding]::ASCII.GetString($buffer, 0, $read)
          foreach ($marker in @($markers.Keys)) {
            if ($chunk.Contains($marker)) { $markers[$marker] = $true }
          }
          if (-not ($markers.Values -contains $false)) { break }
          $tail = $chunk.Substring([Math]::Max(0, $chunk.Length - "NODE_USE_ENV_PROXY".Length))
        }
      } finally {
        $stream.Dispose()
      }
      Write-Output "Electron executable markers (presence only):"
      foreach ($marker in $markers.Keys) { Write-Output "$marker = $($markers[$marker])" }
    } catch {
      Write-Warning "Could not scan '$exe': $($_.Exception.Message)"
    }
  }
}
