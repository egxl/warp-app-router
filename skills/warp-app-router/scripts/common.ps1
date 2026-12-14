function Get-WarpProxyDir {
  if ($env:WARP_APP_ROUTER_DIR) { return $env:WARP_APP_ROUTER_DIR }
  return (Join-Path $env:LOCALAPPDATA "warp-proxy")
}

function Write-Utf8NoBom {
  param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Content
  )
  $parent = Split-Path -Path $Path -Parent
  if ($parent -and -not (Test-Path -LiteralPath $parent)) {
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
  }
  $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($Path, $Content, $utf8NoBom)
}

function ConvertTo-PlainHashtable {
  param([Parameter(ValueFromPipeline = $true)]$InputObject)
  if ($null -eq $InputObject) { return $null }
  if ($InputObject -is [System.Collections.IDictionary]) {
    $ht = @{}
    foreach ($k in $InputObject.Keys) {
      $ht[$k] = ConvertTo-PlainHashtable $InputObject[$k]
    }
    return $ht
  }
  if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
    $ht = @{}
    foreach ($p in $InputObject.PSObject.Properties) {
      $ht[$p.Name] = ConvertTo-PlainHashtable $p.Value
    }
    return $ht
  }
  if ($InputObject -is [System.Collections.IEnumerable] -and -not ($InputObject -is [string])) {
    $list = New-Object System.Collections.ArrayList
    foreach ($item in $InputObject) {
      [void]$list.Add((ConvertTo-PlainHashtable $item))
    }
    return ,($list.ToArray())
  }
  return $InputObject
}

function Get-WarpManifestPath {
  return (Join-Path (Get-WarpProxyDir) "manifest.json")
}

function Read-WarpManifest {
  $path = Get-WarpManifestPath
  if (-not (Test-Path -LiteralPath $path)) {
    return @{ apps = @{} }
  }
  $raw = [System.IO.File]::ReadAllText($path)
  if ([string]::IsNullOrWhiteSpace($raw)) {
    return @{ apps = @{} }
  }
  $parsed = $raw | ConvertFrom-Json
  $ht = ConvertTo-PlainHashtable $parsed
  if (-not ($ht -is [hashtable])) { $ht = @{} }
  if (-not $ht.ContainsKey("apps") -or -not ($ht["apps"] -is [hashtable])) {
    $ht["apps"] = @{}
  }
  return $ht
}

function Save-WarpManifest {
  param([Parameter(Mandatory = $true)][hashtable]$Manifest)
  if (-not $Manifest.ContainsKey("apps") -or $null -eq $Manifest["apps"]) {
    $Manifest["apps"] = @{}
  }
  $json = $Manifest | ConvertTo-Json -Depth 12
  Write-Utf8NoBom -Path (Get-WarpManifestPath) -Content ($json + [Environment]::NewLine)
}

function Find-WarpScheduledTask {
  $knownNames = @("UserWarpProxy", "DJStudioWarpProxy", "AntigravityWarpProxy")
  $allTasks = $null
  try {
    $allTasks = Get-ScheduledTask -ErrorAction SilentlyContinue
  } catch {
    return $null
  }
  if (-not $allTasks) { return $null }

  foreach ($task in $allTasks) {
    foreach ($action in $task.Actions) {
      $cmd = "$($action.Execute) $($action.Arguments)"
      if ($cmd -match "wireproxy\.exe|start-warp-hidden\.vbs") {
        return $task
      }
    }
  }

  foreach ($name in $knownNames) {
    $match = $allTasks | Where-Object { $_.TaskName -eq $name } | Select-Object -First 1
    if ($match) { return $match }
  }

  return $null
}

function Test-WarpReadyz {
  param(
    [string]$ReadyUrl = "http://127.0.0.1:40002/readyz",
    [int]$TimeoutMs = 800
  )
  try {
    $req = [System.Net.WebRequest]::Create($ReadyUrl)
    $req.Proxy = $null
    $req.Timeout = $TimeoutMs
    $resp = $req.GetResponse()
    $code = [int]$resp.StatusCode
    $resp.Close()
    return ($code -eq 200)
  } catch {
    if ($_.Exception -is [System.Net.WebException] -and $_.Exception.Response) {
      $_.Exception.Response.Dispose()
    }
    return $false
  }
}

function Get-WarpMetrics {
  param(
    [string]$MetricsUrl = "http://127.0.0.1:40002/metrics",
    [int]$TimeoutMs = 1500
  )
  $metrics = @{ ok = $false; txBytes = $null; rxBytes = $null; lastHandshake = $null; raw = "" }
  try {
    $request = [System.Net.HttpWebRequest][System.Net.WebRequest]::Create($MetricsUrl)
    $request.Proxy = $null
    $request.Timeout = $TimeoutMs
    $request.ReadWriteTimeout = $TimeoutMs
    $response = $request.GetResponse()
    try {
      $reader = New-Object System.IO.StreamReader($response.GetResponseStream())
      try {
        $metrics.raw = $reader.ReadToEnd()
      } finally {
        $reader.Dispose()
      }
      $metrics.ok = ([int]$response.StatusCode -eq 200)
    } finally {
      $response.Dispose()
    }
  } catch {
    if ($_.Exception -is [System.Net.WebException] -and $_.Exception.Response) {
      $_.Exception.Response.Dispose()
    }
    return $metrics
  }

  $metricNames = @{ txBytes = "tx_bytes"; rxBytes = "rx_bytes"; lastHandshake = "last_handshake_time_sec" }
  foreach ($key in $metricNames.Keys) {
    $name = $metricNames[$key]
    # wireproxy uses WireGuard UAPI key=value lines. Also accept Prometheus samples with optional labels.
    $sample = [regex]::Match($metrics.raw, "(?m)^[ \t]*(?:[a-zA-Z0-9_:]+_)?${name}(?:\{[^\r\n]*\})?(?:[ \t]*=[ \t]*|[ \t]+)([0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)(?=[\s]|$)")
    if ($sample.Success) {
      $integer = [uint64]0
      if ([uint64]::TryParse($sample.Groups[1].Value, [ref]$integer)) {
        $metrics[$key] = $integer
      } else {
        $number = [double]0
        if ([double]::TryParse($sample.Groups[1].Value, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$number)) {
          $metrics[$key] = $number
        }
      }
    }
  }
  return $metrics
}

function Test-PowerShellAllowsLocalScripts {
  return ((Get-ExecutionPolicy) -in @("Bypass", "Unrestricted", "RemoteSigned"))
}

function Invoke-WinInetSettingsRefresh {
  if (-not ("WarpAppRouter.WinInet" -as [type])) {
    Add-Type -Namespace WarpAppRouter -Name WinInet -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("wininet.dll", SetLastError = true)]
public static extern bool InternetSetOption(System.IntPtr hInternet, int option, System.IntPtr buffer, int length);
'@
  }
  $changed = [WarpAppRouter.WinInet]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0)
  $refreshed = [WarpAppRouter.WinInet]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0)
  if (-not ($changed -and $refreshed)) { throw "Windows could not refresh the current user's WinINet settings." }
}

function Get-WarpUserProxyRegistryPath {
  return "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
}

function Restore-WarpUserProxy {
  param([Parameter(Mandatory = $true)][hashtable]$Backup)
  $path = Get-WarpUserProxyRegistryPath
  foreach ($name in @("ProxyEnable", "ProxyServer", "ProxyOverride")) {
    $original = $Backup[$name]
    if ($original.exists) {
      New-ItemProperty -LiteralPath $path -Name $name -Value $original.value -PropertyType $original.kind -Force -ErrorAction Stop | Out-Null
    } elseif ((Get-Item -LiteralPath $path -ErrorAction Stop).Property -contains $name) {
      Remove-ItemProperty -LiteralPath $path -Name $name -ErrorAction Stop
    }
  }
  Invoke-WinInetSettingsRefresh
}

function Remove-WarpFirefoxBlock {
  param([AllowEmptyString()][string]$Content)
  return ($Content -replace '(?ms)^// >>> warp-app-router start[ \t]*\r?\n.*?^// <<< warp-app-router end[ \t]*(?:\r?\n|\z)', '')
}

function New-WarpProxyConfig {
  param([string]$ProfilePath, [string]$Endpoint)
  $out = New-Object System.Collections.Generic.List[string]
  $section = ""
  foreach ($line in (Get-Content -LiteralPath $ProfilePath -ErrorAction Stop)) {
    $trim = $line.Trim()
    if ($trim -match '^\[(.+)\]$') {
      if ($section -eq "Interface" -and $Matches[1] -eq "Peer") {
        $out.Add("CheckAlive = 1.1.1.1")
        $out.Add("CheckAliveInterval = 5")
      }
      $section = $Matches[1]
    }
    if ($section -eq "Interface" -and $trim -match '^DNS\s*=') {
      $out.Add("DNS = 1.1.1.1, 1.0.0.1, 2606:4700:4700::1111, 2606:4700:4700::1001")
    } elseif ($section -eq "Peer" -and $trim -match '^Endpoint\s*=') {
      $out.Add("Endpoint = $Endpoint")
      $out.Add("PersistentKeepalive = 25")
    } else {
      $out.Add($line)
    }
  }
  $out.AddRange([string[]]@("", "[Resolve]", "", "[Socks5]", "BindAddress = 127.0.0.1:40000", "", "[http]", "BindAddress = 127.0.0.1:40001"))
  return (($out -join "`n") + "`n")
}

function Add-UserPathEntry {
  param([Parameter(Mandatory = $true)][string]$Entry)
  $normalizedTarget = $Entry.TrimEnd('\')
  $current = [Environment]::GetEnvironmentVariable("Path", "User")
  $parts = @()
  if (-not [string]::IsNullOrWhiteSpace($current)) {
    $parts = $current -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
  }
  foreach ($p in $parts) {
    if ($p.TrimEnd('\') -ieq $normalizedTarget) {
      return $false
    }
  }
  $newParts = @($Entry) + $parts
  $newPath = ($newParts -join ';')
  [Environment]::SetEnvironmentVariable("Path", $newPath, "User")
  if (-not (($env:PATH -split ';' | ForEach-Object { $_.TrimEnd('\') }) -contains $normalizedTarget)) {
    $env:PATH = "$Entry;$env:PATH"
  }
  return $true
}

function Format-ProcessArguments {
  param([string[]]$Arguments)
  if (-not $Arguments -or $Arguments.Count -eq 0) { return "" }
  $quoted = foreach ($arg in $Arguments) {
    if ($null -eq $arg) { continue }
    if ($arg -eq "") {
      '""'
    } elseif ($arg -match '[\s"]') {
      '"' + ($arg -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
    } else {
      $arg
    }
  }
  return ($quoted -join ' ')
}
