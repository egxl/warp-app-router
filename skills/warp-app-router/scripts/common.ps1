function Get-WarpProxyDir {
  return (Join-Path $env:LOCALAPPDATA "warp-proxy")
}

function Write-Utf8NoBom {
  param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)][string]$Content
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
      if ($cmd -match "wireproxy\.exe") {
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
    $req.Timeout = $TimeoutMs
    $resp = $req.GetResponse()
    $code = [int]$resp.StatusCode
    $resp.Close()
    return ($code -eq 200)
  } catch {
    return $false
  }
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
