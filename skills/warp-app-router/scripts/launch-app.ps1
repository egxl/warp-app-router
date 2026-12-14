$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

if ($args.Count -lt 1) {
  throw "Usage: launch-app.ps1 <AppName> [args...]"
}

if ($args[0] -eq "-App" -and $args.Count -ge 2) {
  $App = [string]$args[1]
  $PassThruArgs = if ($args.Count -gt 2) { @($args[2..($args.Count - 1)]) } else { @() }
} else {
  $App = [string]$args[0]
  $PassThruArgs = if ($args.Count -gt 1) { @($args[1..($args.Count - 1)]) } else { @() }
}

$dir = Get-WarpProxyDir
$manifest = Read-WarpManifest
$apps = $manifest["apps"]

if (-not $apps.ContainsKey($App)) {
  throw "App '$App' is not registered in $(Get-WarpManifestPath)."
}

$entry = $apps[$App]
$exe = [string]$entry["exe"]
if (-not $exe -or -not (Test-Path -LiteralPath $exe)) {
  throw "Executable for '$App' not found: $exe"
}

$workingDir = [string]$entry["workingDir"]
if ([string]::IsNullOrWhiteSpace($workingDir)) {
  $workingDir = Split-Path -Path $exe -Parent
}

& (Join-Path $dir "ensure-warp-proxy.ps1") | Out-Null
$proxyReady = ($LASTEXITCODE -eq 0)

$argList = New-Object System.Collections.Generic.List[string]
if ($proxyReady) {
  $env:HTTP_PROXY = "http://127.0.0.1:40001"
  $env:HTTPS_PROXY = "http://127.0.0.1:40001"
  $env:NO_PROXY = "localhost,127.0.0.1,::1"
  if ($entry["electron"] -eq $true) {
    $env:NODE_USE_ENV_PROXY = "1"
    $argList.Add("--use-env-proxy")
    $argList.Add("--proxy-server=http://127.0.0.1:40001")
    $argList.Add("--proxy-bypass-list=<-loopback>")
  }
}

if ($entry.ContainsKey("extraArgs") -and $entry["extraArgs"]) {
  foreach ($a in @($entry["extraArgs"])) {
    if (-not [string]::IsNullOrEmpty([string]$a)) {
      $argList.Add([string]$a)
    }
  }
}

foreach ($a in $PassThruArgs) {
  $argList.Add([string]$a)
}

$joinedArgs = Format-ProcessArguments -Arguments ($argList.ToArray())
if (-not [string]::IsNullOrEmpty($joinedArgs)) {
  Start-Process -FilePath $exe -ArgumentList $joinedArgs -WorkingDirectory $workingDir
} else {
  Start-Process -FilePath $exe -WorkingDirectory $workingDir
}
