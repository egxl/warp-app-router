<#
.SYNOPSIS
  Tests Cloudflare WARP UDP endpoints with an isolated wireproxy process and optionally applies the first working endpoint.
#>
param(
  [ValidateNotNullOrEmpty()][string[]]$Endpoints = @(
    "162.159.192.1:2408", "162.159.192.1:500", "162.159.192.1:4500", "162.159.192.1:1701",
    "162.159.193.1:2408", "162.159.193.1:500", "162.159.193.1:4500", "162.159.193.1:1701"
  ),
  [ValidateRange(1, 2147483647)][int]$TimeoutSeconds = 6,
  [switch]$Apply
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

$dir = Get-WarpProxyDir
$exe = Join-Path $dir "wireproxy.exe"
$configPath = Join-Path $dir "wireproxy.conf"
$profilePath = Join-Path $dir "wgcf-profile.conf"
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw "Missing $exe. Run setup-warp-proxy.ps1 first." }
foreach ($endpoint in $Endpoints) {
  if ($endpoint -notmatch '^(?:[a-z0-9.-]+|\[[0-9a-f:.]+\]):([0-9]{1,5})\z' -or [int]$Matches[1] -notin 1..65535) {
    throw "Invalid WARP endpoint '$endpoint'. Supply host:port or [IPv6]:port."
  }
}

$hadConfig = Test-Path -LiteralPath $configPath -PathType Leaf
if ($hadConfig) {
  $config = [IO.File]::ReadAllText($configPath)
} elseif (Test-Path -LiteralPath $profilePath -PathType Leaf) {
  $config = New-WarpProxyConfig -ProfilePath $profilePath -Endpoint $Endpoints[0]
} else {
  throw "Missing $configPath and $profilePath."
}

$endpointPattern = '(?im)^[ \t]*Endpoint[ \t]*=[^\r\n]+'
if ([regex]::Matches($config, $endpointPattern).Count -ne 1) {
  throw "Endpoint probing requires one inline Endpoint entry in the WireGuard configuration."
}

# Carry over only WireGuard and DNS sections. Custom listeners could collide with the live daemon.
$probeSections = [regex]::Split($config, '(?m)(?=^[ \t]*\[)') |
  Where-Object { $_ -match '^[ \t]*\[(Interface|Peer|Resolve)\]' }
$probeConfig = ($probeSections -join "") + "`r`n[Socks5]`r`nBindAddress = 127.0.0.1:40100`r`n`r`n[http]`r`nBindAddress = 127.0.0.1:40101`r`n"

$results = foreach ($endpoint in $Endpoints) {
  $listeners = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()
  if ($listeners | Where-Object { $_.Port -in @(40100, 40101, 40102) }) {
    throw "A probe port (40100, 40101, or 40102) is already in use."
  }

  $tempConfig = Join-Path $env:TEMP ("warp-probe-" + [Guid]::NewGuid().ToString("N") + ".conf")
  $process = $null
  $ready = $false
  $metrics = @{}
  try {
    Write-Utf8NoBom -Path $tempConfig -Content ($probeConfig -replace $endpointPattern, "Endpoint = $endpoint")
    $process = Start-Process -FilePath $exe -ArgumentList "-c `"$tempConfig`" -i 127.0.0.1:40102 -s" -WorkingDirectory $dir -WindowStyle Hidden -PassThru
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while (-not $process.HasExited -and $timer.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
      $ready = Test-WarpReadyz -ReadyUrl "http://127.0.0.1:40102/readyz" -TimeoutMs 250
      $sample = Get-WarpMetrics -MetricsUrl "http://127.0.0.1:40102/metrics" -TimeoutMs 250
      if ($sample.ok) { $metrics = $sample }
      if ($ready) {
        $ready = [bool](Get-NetTCPConnection -LocalAddress "127.0.0.1" -LocalPort 40102 -State Listen -OwningProcess $process.Id -ErrorAction SilentlyContinue)
        break
      }
      Start-Sleep -Milliseconds 200
    }
  } finally {
    try {
      if ($process) {
        try {
          if (-not $process.HasExited) { $process.Kill() }
        } catch [InvalidOperationException] {
          if (-not $process.HasExited) { throw }
        }
        if (-not $process.WaitForExit(5000)) { throw "Endpoint probe process did not stop." }
      }
    } finally {
      if ($process) { $process.Dispose() }
      if (Test-Path -LiteralPath $tempConfig) { Remove-Item -LiteralPath $tempConfig -Force }
    }
  }
  [pscustomobject]@{
    Endpoint = $endpoint
    Ready = $ready
    TxBytes = $metrics.txBytes
    RxBytes = $metrics.rxBytes
    LastHandshake = $metrics.lastHandshake
  }
  if ($Apply -and $ready) { break }
}

$results | Format-Table -AutoSize
$winner = $results | Where-Object { $_.Ready } | Select-Object -First 1
if (-not $winner) {
  Write-Warning "No WARP UDP endpoint returned 200 OK on /readyz."
  exit 1
}
if (-not $Apply) { exit 0 }

function Get-ConfiguredWireproxy {
  $pattern = '(?:^|\s)(?:-c|--config)(?:\s+|=)"?' + [regex]::Escape($configPath) + '(?:"|\s|$)'
  Get-CimInstance -ClassName Win32_Process -Filter "Name = 'wireproxy.exe'" |
    Where-Object { $_.CommandLine -match $pattern }
}

function Stop-ConfiguredWireproxy {
  param($Processes)
  foreach ($instance in $Processes) {
    $running = Get-Process -Id $instance.ProcessId -ErrorAction SilentlyContinue
    if ($running -and $running.ProcessName -eq "wireproxy") {
      Stop-Process -InputObject $running -Force
      if (-not $running.WaitForExit(5000)) { throw "The configured wireproxy process did not stop." }
    }
  }
}

$runningProxy = @(Get-ConfiguredWireproxy)
if ($runningProxy.Count -eq 0 -and (Test-WarpReadyz)) {
  throw "The ready proxy on port 40002 is not running with '$configPath'. Stop that instance before applying a new endpoint."
}
$ensure = Join-Path $dir "ensure-warp-proxy.ps1"
if (-not (Test-Path -LiteralPath $ensure -PathType Leaf)) {
  $ensure = Join-Path $PSScriptRoot "ensure-warp-proxy.ps1"
}
$originalBytes = if ($hadConfig) { ,([IO.File]::ReadAllBytes($configPath)) }

try {
  Write-Utf8NoBom -Path $configPath -Content ($config -replace $endpointPattern, "Endpoint = $($winner.Endpoint)")
  Stop-ConfiguredWireproxy -Processes $runningProxy
  & $ensure
  if ($LASTEXITCODE -ne 0 -or -not (Test-WarpReadyz)) {
    throw "The restarted proxy did not return 200 OK on port 40002."
  }
} catch {
  Write-Warning "Could not apply $($winner.Endpoint): $($_.Exception.Message)"
  if ($hadConfig) {
    [IO.File]::WriteAllBytes($configPath, $originalBytes)
  } elseif (Test-Path -LiteralPath $configPath) {
    Remove-Item -LiteralPath $configPath -Force
  }
  Stop-ConfiguredWireproxy -Processes @(Get-ConfiguredWireproxy)
  if ($hadConfig) { & $ensure }
  exit 1
}

Write-Output "Applied $($winner.Endpoint). WARP /readyz returned 200 OK."
exit 0
