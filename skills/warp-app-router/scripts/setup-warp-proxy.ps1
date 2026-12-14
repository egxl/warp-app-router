<#
.SYNOPSIS
  Idempotently bootstraps or reuses the shared non-admin Cloudflare WARP proxy in %LOCALAPPDATA%\warp-proxy.
#>
param(
  [switch]$Force,
  [string]$Endpoint = "162.159.192.1:2408",
  [string]$TaskName = "UserWarpProxy",
  [switch]$NoAutoProbe
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$dir = Get-WarpProxyDir
$binDir = Join-Path $dir "bin"
New-Item -ItemType Directory -Path $dir -Force | Out-Null
New-Item -ItemType Directory -Path $binDir -Force | Out-Null

# Always sync generic launcher scripts owned by warp-app-router
foreach ($file in @("common.ps1", "launch-app.ps1", "launch-app.vbs", "start-warp-hidden.vbs", "probe-warp-endpoints.ps1")) {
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
  Write-Utf8NoBom -Path $wireproxyConf -Content (New-WarpProxyConfig -ProfilePath $profileConf -Endpoint $Endpoint)
  Write-Output "Wrote $wireproxyConf"
}

$existingTask = Find-WarpScheduledTask
if ($existingTask -and -not $Force) {
  Write-Output "Reusing existing Scheduled Task: $($existingTask.TaskName)"
} else {
  $wscript = Join-Path $env:WINDIR "System32\wscript.exe"
  $launcher = Join-Path $dir "start-warp-hidden.vbs"
  $action = New-ScheduledTaskAction -Execute $wscript -Argument "`"$launcher`"" -WorkingDirectory $dir
  $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
  if ($existingTask) {
    Set-ScheduledTask -TaskName $existingTask.TaskName -TaskPath $existingTask.TaskPath -Action $action -Settings $settings | Out-Null
    Write-Output "Updated Scheduled Task: $($existingTask.TaskName)"
  } else {
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Description "Non-admin user-space Cloudflare WARP proxy (wireproxy)" | Out-Null
    Write-Output "Registered Scheduled Task: $TaskName"
  }
}

& (Join-Path $dir "ensure-warp-proxy.ps1")
if ($LASTEXITCODE -ne 0 -and -not $NoAutoProbe) {
  Write-Output "WARP did not become ready. Probing alternate UDP endpoints."
  & (Join-Path $dir "probe-warp-endpoints.ps1") -Apply
}
if ($LASTEXITCODE -eq 0) {
  Write-Output "WARP proxy is ready on 127.0.0.1:40001 (health: 127.0.0.1:40002/readyz)."
} else {
  Write-Warning "WARP proxy setup finished, but /readyz did not return 200 OK yet. Run check-warp-proxy.ps1 to diagnose."
}
