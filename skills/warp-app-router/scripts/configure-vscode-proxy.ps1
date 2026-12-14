<#
.SYNOPSIS
  Configures http.proxy and http.proxySupport in a VS Code or fork IDE settings.json and backs up prior values.
#>
param(
  [Parameter(Mandatory = $true)][string]$Name,
  [Parameter(Mandatory = $true)][string]$SettingsPath
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

if ($Name -notmatch '^[a-zA-Z0-9._-]+$') {
  throw "Invalid -Name '$Name'. Use only letters, digits, '.', '_', or '-'."
}

function Remove-JsonComments {
  param([string]$Text)
  $sb = New-Object System.Text.StringBuilder
  $inString = $false
  $escape = $false
  $i = 0
  $len = $Text.Length
  while ($i -lt $len) {
    $ch = $Text[$i]
    if ($inString) {
      [void]$sb.Append($ch)
      if ($escape) {
        $escape = $false
      } elseif ($ch -eq '\') {
        $escape = $true
      } elseif ($ch -eq '"') {
        $inString = $false
      }
      $i++
      continue
    }
    if ($ch -eq '"') {
      $inString = $true
      [void]$sb.Append($ch)
      $i++
      continue
    }
    if ($ch -eq '/' -and ($i + 1) -lt $len -and $Text[$i + 1] -eq '/') {
      while ($i -lt $len -and $Text[$i] -ne "`n" -and $Text[$i] -ne "`r") { $i++ }
      continue
    }
    [void]$sb.Append($ch)
    $i++
  }
  return $sb.ToString()
}

$settingsObj = @{}
if (Test-Path -LiteralPath $SettingsPath -PathType Leaf) {
  $raw = [System.IO.File]::ReadAllText($SettingsPath)
  if (-not [string]::IsNullOrWhiteSpace($raw)) {
    $clean = Remove-JsonComments -Text $raw
    try {
      $parsed = $clean | ConvertFrom-Json
      $ht = ConvertTo-PlainHashtable $parsed
      if ($ht -is [hashtable]) { $settingsObj = $ht }
    } catch {
      throw "Failed to parse JSON in '$SettingsPath'. Fix syntax errors before configuring proxy."
    }
  }
}

$manifest = Read-WarpManifest
$apps = $manifest["apps"]
$appEntry = if ($apps.ContainsKey($Name)) { $apps[$Name] } else { @{} }

if (-not $appEntry.ContainsKey("vscode") -or $appEntry["vscode"]["settingsPath"] -ne $SettingsPath) {
  $appEntry["vscode"] = @{
    settingsPath = $SettingsPath
    hadProxy = $settingsObj.ContainsKey("http.proxy")
    proxyValue = if ($settingsObj.ContainsKey("http.proxy")) { $settingsObj["http.proxy"] } else { $null }
    hadProxySupport = $settingsObj.ContainsKey("http.proxySupport")
    proxySupportValue = if ($settingsObj.ContainsKey("http.proxySupport")) { $settingsObj["http.proxySupport"] } else { $null }
  }
}

$settingsObj["http.proxy"] = "http://127.0.0.1:40001"
$settingsObj["http.proxySupport"] = "on"

$json = $settingsObj | ConvertTo-Json -Depth 12
Write-Utf8NoBom -Path $SettingsPath -Content ($json + [Environment]::NewLine)

$apps[$Name] = $appEntry
$manifest["apps"] = $apps
Save-WarpManifest -Manifest $manifest

Write-Output "Updated VS Code proxy settings in: $SettingsPath"
