<#
.SYNOPSIS
  Rolls back shortcut, CLI, VS Code, Firefox, and user proxy changes recorded in manifest.json.
#>
param(
  [Parameter(Mandatory = $true)][string]$Name
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

$manifest = Read-WarpManifest
$apps = $manifest["apps"]

if (-not $apps.ContainsKey($Name)) {
  Write-Warning "No entry for '$Name' found in $(Get-WarpManifestPath)."
  exit 0
}

$entry = $apps[$Name]
if ($entry.ContainsKey("shortcuts") -and $entry["shortcuts"]) {
  $shell = New-Object -ComObject WScript.Shell
  foreach ($scBackup in @($entry["shortcuts"])) {
    $lnkPath = [string]$scBackup["path"]
    if ([string]::IsNullOrWhiteSpace($lnkPath)) { continue }
    if ($scBackup["createdByWrapper"] -eq $true) {
      if (Test-Path -LiteralPath $lnkPath) {
        Remove-Item -LiteralPath $lnkPath -Force
        Write-Output "Removed wrapper-created shortcut: $lnkPath"
      }
      continue
    }
    if (Test-Path -LiteralPath $lnkPath) {
      $sc = $shell.CreateShortcut($lnkPath)
      $sc.TargetPath = [string]$scBackup["originalTarget"]
      $sc.Arguments = [string]$scBackup["originalArguments"]
      $sc.WorkingDirectory = [string]$scBackup["originalWorkingDirectory"]
      if ($scBackup["originalIconLocation"]) {
        $sc.IconLocation = [string]$scBackup["originalIconLocation"]
      }
      $sc.Save()
      Write-Output "Restored shortcut: $lnkPath"
    }
  }
}

if ($entry.ContainsKey("cli") -and $entry["cli"]) {
  $cli = $entry["cli"]
  foreach ($key in @("cmdPath", "ps1Path")) {
    $p = [string]$cli[$key]
    if ($p -and (Test-Path -LiteralPath $p)) {
      Remove-Item -LiteralPath $p -Force
      Write-Output "Removed CLI shim: $p"
    }
  }
}

if ($entry.ContainsKey("vscode") -and $entry["vscode"]) {
  $vs = $entry["vscode"]
  $settingsPath = [string]$vs["settingsPath"]
  if ($settingsPath -and (Test-Path -LiteralPath $settingsPath -PathType Leaf)) {
    $raw = [System.IO.File]::ReadAllText($settingsPath)
    if (-not [string]::IsNullOrWhiteSpace($raw)) {
      $parsed = $raw | ConvertFrom-Json
      $settingsObj = ConvertTo-PlainHashtable $parsed
      if ($settingsObj -is [hashtable]) {
        if ($vs["hadProxy"] -eq $true) {
          $settingsObj["http.proxy"] = $vs["proxyValue"]
        } else {
          $settingsObj.Remove("http.proxy")
        }
        if ($vs["hadProxySupport"] -eq $true) {
          $settingsObj["http.proxySupport"] = $vs["proxySupportValue"]
        } else {
          $settingsObj.Remove("http.proxySupport")
        }
        $json = $settingsObj | ConvertTo-Json -Depth 12
        Write-Utf8NoBom -Path $settingsPath -Content ($json + [Environment]::NewLine)
        Write-Output "Reverted VS Code proxy settings in: $settingsPath"
      }
    }
  }
}

if ($entry["browser"]) {
  $browser = $entry["browser"]
  $userJs = Join-Path $browser.profilePath "user.js"
  if (Test-Path -LiteralPath $userJs -PathType Leaf) {
    $original = [IO.File]::ReadAllText($userJs)
    $remaining = Remove-WarpFirefoxBlock $original
    if ($browser.createdByWrapper -eq $true -and [string]::IsNullOrWhiteSpace($remaining)) {
      Remove-Item -LiteralPath $userJs
    } elseif ($remaining -cne $original) {
      Write-Utf8NoBom -Path $userJs -Content $remaining
    }
    Write-Output "Removed managed Firefox preferences from: $userJs"
  }
}

if ($entry["userProxy"]) {
  Restore-WarpUserProxy -Backup $entry["userProxy"]
  Write-Output "Restored the previous Windows user proxy settings."
}

$apps.Remove($Name)
$manifest["apps"] = $apps
Save-WarpManifest -Manifest $manifest
Write-Output "Unwrapped '$Name' and removed it from $(Get-WarpManifestPath)."
