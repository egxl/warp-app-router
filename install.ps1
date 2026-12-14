<#
.SYNOPSIS
  Installs the warp-app-router skill into Antigravity's global skills directory.
#>
param(
  [string]$TargetDir = "$env:USERPROFILE\.gemini\config\skills\warp-app-router",
  [switch]$Force
)

$ErrorActionPreference = "Stop"

$sourceDir = Join-Path $PSScriptRoot "skills\warp-app-router"
if (-not (Test-Path -LiteralPath $sourceDir)) {
  throw "Source skill directory not found: $sourceDir"
}

$parentDir = Split-Path -Path $TargetDir -Parent
if (-not (Test-Path -LiteralPath $parentDir)) {
  New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
}

if (Test-Path -LiteralPath $TargetDir) {
  Remove-Item -LiteralPath $TargetDir -Recurse -Force
}

Copy-Item -LiteralPath $sourceDir -Destination $TargetDir -Recurse -Force

$skillMd = Join-Path $TargetDir "SKILL.md"
if (-not (Test-Path -LiteralPath $skillMd)) {
  throw "Installation failed: missing $skillMd"
}

$scriptsDir = Join-Path $TargetDir "scripts"
$psScripts = Get-ChildItem -LiteralPath $scriptsDir -Filter "*.ps1" -File
if ($psScripts.Count -eq 0) {
  throw "Installation failed: no PowerShell scripts found in $scriptsDir"
}

foreach ($script in $psScripts) {
  $tokens = $null
  $errors = $null
  [System.Management.Automation.Language.Parser]::ParseFile($script.FullName, [ref]$tokens, [ref]$errors) | Out-Null
  if ($errors -and $errors.Count -gt 0) {
    $msg = ($errors | ForEach-Object { "$($script.Name):$($_.Extent.StartLineNumber) $($_.Message)" }) -join "; "
    throw "PowerShell syntax error(s) in installed script: $msg"
  }
}

Write-Output "Installed warp-app-router skill to: $TargetDir"
Write-Output "Validated $($psScripts.Count) PowerShell scripts with 0 syntax errors."
Write-Output "Try asking Antigravity: 'Route <AppName> through Cloudflare WARP'"
