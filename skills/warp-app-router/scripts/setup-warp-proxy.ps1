<#
.SYNOPSIS
  Idempotently bootstraps or reuses the shared non-admin Cloudflare WARP proxy in %LOCALAPPDATA%\warp-proxy.
#>
param(
  [switch]$Force,
  [string]$Endpoint = "162.159.192.1:2408",
  [string]$TaskName = "UserWarpProxy"
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$dir = Get-WarpProxyDir
$binDir = Join-Path $dir "bin"
New-Item -ItemType Directory -Path $dir -Force | Out-Null
New-Item -ItemType Directory -Path $binDir -Force | Out-Null

# Always sync generic launcher scripts owned by warp-app-router
foreach ($file in @("common.ps1", "launch-app.ps1", "launch-app.vbs")) {
  Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination (Join-Path $dir $file) -Force
}

# Deploy ensure/check scripts if missing or -Force
foreach ($file in @("ensure-warp-proxy.ps1", "check-warp-proxy.ps1")) {
  $dest = Join-Path $dir $file
  if ($Force -or -not (Test-Path -LiteralPath $dest)) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination $dest -Force
  }
}

function Get-GitHubReleaseAssetUrl {
  param(
    [Parameter(Mandatory = $true)][string]$Repo,
    [Parameter(Mandatory = $true)][string]$AssetPattern
  )
  $headers = @{ "User-Agent" = "warp-app-router" }
  $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers $headers
  $asset = $release.assets | Where-Object { $_.name -like $AssetPattern } | Select-Object -First 1
  if (-not $asset) {
    throw "No release asset matching '$AssetPattern' found in $Repo."
  }
  return $asset.browser_download_url
}

$wgcfExe = Join-Path $dir "wgcf.exe"
if (-not (Test-Path -LiteralPath $wgcfExe)) {
  Write-Output "Downloading wgcf.exe from ViRb3/wgcf..."
  $wgcfUrl = Get-GitHubReleaseAssetUrl -Repo "ViRb3/wgcf" -AssetPattern "*windows_amd64.exe"
  Invoke-WebRequest -Uri $wgcfUrl -OutFile $wgcfExe -UseBasicParsing
}

$wireproxyExe = Join-Path $dir "wireproxy.exe"
if (-not (Test-Path -LiteralPath $wireproxyExe)) {
  Write-Output "Downloading wireproxy.exe from windtf/wireproxy..."
  $wpUrl = Get-GitHubReleaseAssetUrl -Repo "windtf/wireproxy" -AssetPattern "*windows_amd64.tar.gz"
  $tmpDir = Join-Path $env:TEMP ("warp-wp-" + [Guid]::NewGuid().ToString("N"))
  New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
  try {
    $archive = Join-Path $tmpDir "wireproxy.tar.gz"
    Invoke-WebRequest -Uri $wpUrl -OutFile $archive -UseBasicParsing
    & tar.exe -xzf $archive -C $tmpDir
    if ($LASTEXITCODE -ne 0) { throw "Failed to extract $archive" }
    $extracted = Get-ChildItem -Path $tmpDir -Filter "wireproxy.exe" -Recurse -File | Select-Object -First 1
    if (-not $extracted) { throw "wireproxy.exe not found inside archive" }
    Copy-Item -LiteralPath $extracted.FullName -Destination $wireproxyExe -Force
  } finally {
    Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
  }
}

$accountToml = Join-Path $dir "wgcf-account.toml"
$profileConf = Join-Path $dir "wgcf-profile.conf"

Push-Location $dir
try {
  if (-not (Test-Path -LiteralPath $accountToml)) {
    Write-Output "Registering Cloudflare WARP account via wgcf..."
    & $wgcfExe register --accept-tos
    if ($LASTEXITCODE -ne 0) { throw "wgcf register failed (exit $LASTEXITCODE)" }
  }
  if (-not (Test-Path -LiteralPath $profileConf)) {
    Write-Output "Generating WireGuard profile via wgcf..."
    & $wgcfExe generate
    if ($LASTEXITCODE -ne 0) { throw "wgcf generate failed (exit $LASTEXITCODE)" }
  }
} finally {
  Pop-Location
}

$wireproxyConf = Join-Path $dir "wireproxy.conf"
if ($Force -or -not (Test-Path -LiteralPath $wireproxyConf)) {
  if (-not (Test-Path -LiteralPath $profileConf)) {
    throw "Cannot build wireproxy.conf: missing $profileConf"
  }
  $lines = Get-Content -LiteralPath $profileConf
  $out = New-Object System.Collections.Generic.List[string]
  $inInterface = $false
  $inPeer = $false
  foreach ($line in $lines) {
    $trim = $line.Trim()
    if ($trim -eq "[Interface]") {
      $inInterface = $true
      $inPeer = $false
      $out.Add($line)
      continue
    }
    if ($trim -eq "[Peer]") {
      if ($inInterface) {
        $out.Add("CheckAlive = 1.1.1.1")
        $out.Add("CheckAliveInterval = 5")
      }
      $inInterface = $false
      $inPeer = $true
      $out.Add($line)
      continue
    }
    if ($inInterface -and $trim -match "^DNS\s*=") {
      $out.Add("DNS = 1.1.1.1, 1.0.0.1, 2606:4700:4700::1111, 2606:4700:4700::1001")
      continue
    }
    if ($inPeer -and $trim -match "^Endpoint\s*=") {
      $out.Add("Endpoint = $Endpoint")
      $out.Add("PersistentKeepalive = 25")
      continue
    }
    $out.Add($line)
  }
  $out.Add("")
  $out.Add("[Resolve]")
  $out.Add("")
  $out.Add("[Socks5]")
  $out.Add("BindAddress = 127.0.0.1:40000")
  $out.Add("")
  $out.Add("[http]")
  $out.Add("BindAddress = 127.0.0.1:40001")

  Write-Utf8NoBom -Path $wireproxyConf -Content (($out -join "`n") + "`n")
  Write-Output "Wrote $wireproxyConf"
}

$existingTask = Find-WarpScheduledTask
if ($existingTask) {
  Write-Output "Reusing existing Scheduled Task: $($existingTask.TaskName)"
} else {
  $action = New-ScheduledTaskAction -Execute $wireproxyExe -Argument "-c `"$wireproxyConf`" -i 127.0.0.1:40002 -s" -WorkingDirectory $dir
  $trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
  $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
  Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Description "Non-admin user-space Cloudflare WARP proxy (wireproxy)" | Out-Null
  Write-Output "Registered Scheduled Task: $TaskName"
}

& (Join-Path $dir "ensure-warp-proxy.ps1")
if ($LASTEXITCODE -eq 0) {
  Write-Output "WARP proxy is ready on 127.0.0.1:40001 (health: 127.0.0.1:40002/readyz)."
} else {
  Write-Warning "WARP proxy setup finished, but /readyz did not return 200 OK yet. Run check-warp-proxy.ps1 to diagnose."
}
