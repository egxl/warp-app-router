<#
.SYNOPSIS
  Creates .cmd and .ps1 CLI shims in %LOCALAPPDATA%\warp-proxy\bin routed through the WARP proxy.
#>
param(
  [Parameter(Mandatory = $true)][string]$Name,
  [Parameter(Mandatory = $true)][string]$ExePath
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

if ($Name -notmatch '^[a-zA-Z0-9._-]+$') {
  throw "Invalid -Name '$Name'. Use only letters, digits, '.', '_', or '-'."
}
if (-not (Test-Path -LiteralPath $ExePath -PathType Leaf)) {
  throw "Executable not found: $ExePath"
}

$resolvedExe = (Resolve-Path -LiteralPath $ExePath).Path
$dir = Get-WarpProxyDir
$binDir = Join-Path $dir "bin"
New-Item -ItemType Directory -Path $binDir -Force | Out-Null

foreach ($file in @("common.ps1", "ensure-warp-proxy.ps1")) {
  $dest = Join-Path $dir $file
  if (-not (Test-Path -LiteralPath $dest)) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination $dest -Force
  }
}

$cmdPath = Join-Path $binDir "$Name.cmd"
$ps1Path = Join-Path $binDir "$Name.ps1"

$cmdContent = @"
@echo off
setlocal
powershell.exe -NoProfile -InputFormat None -ExecutionPolicy Bypass -File "%LOCALAPPDATA%\warp-proxy\ensure-warp-proxy.ps1" >nul 2>&1
if %errorlevel% equ 0 (
  set "HTTP_PROXY=http://127.0.0.1:40001"
  set "HTTPS_PROXY=http://127.0.0.1:40001"
  set "NO_PROXY=localhost,127.0.0.1,::1"
  set "NODE_USE_ENV_PROXY=1"
)
"$resolvedExe" %*
exit /b %errorlevel%
"@

$ps1Content = @"
`$dir = "`$env:LOCALAPPDATA\warp-proxy"
& "`$dir\ensure-warp-proxy.ps1" | Out-Null
`$proxyReady = (`$LASTEXITCODE -eq 0)

`$saved = @{}
foreach (`$k in @("HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "NODE_USE_ENV_PROXY")) {
  `$saved[`$k] = [Environment]::GetEnvironmentVariable(`$k, "Process")
}

try {
  if (`$proxyReady) {
    `$env:HTTP_PROXY = "http://127.0.0.1:40001"
    `$env:HTTPS_PROXY = "http://127.0.0.1:40001"
    `$env:NO_PROXY = "localhost,127.0.0.1,::1"
    `$env:NODE_USE_ENV_PROXY = "1"
  }
  & "$resolvedExe" @args
  exit `$LASTEXITCODE
} finally {
  foreach (`$k in `$saved.Keys) {
    [Environment]::SetEnvironmentVariable(`$k, `$saved[`$k], "Process")
  }
}
"@

Write-Utf8NoBom -Path $cmdPath -Content ($cmdContent.Replace("`r`n", "`n").Replace("`n", "`r`n"))
Write-Utf8NoBom -Path $ps1Path -Content ($ps1Content + "`n")

$addedPath = Add-UserPathEntry -Entry $binDir

$manifest = Read-WarpManifest
$apps = $manifest["apps"]
$appEntry = if ($apps.ContainsKey($Name)) { $apps[$Name] } else { @{} }
$appEntry["cli"] = @{
  command = $Name
  exe = $resolvedExe
  cmdPath = $cmdPath
  ps1Path = $ps1Path
}
$apps[$Name] = $appEntry
$manifest["apps"] = $apps
Save-WarpManifest -Manifest $manifest

Write-Output "Created CLI shims: $cmdPath, $ps1Path"
if ($addedPath) {
  Write-Output "Prepended '$binDir' to User PATH. Open a new terminal for PATH changes to take effect."
}
