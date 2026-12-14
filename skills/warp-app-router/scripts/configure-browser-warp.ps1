<#
.SYNOPSIS
  Configures Firefox for OAuth handoff, reports Chrome policy, or manages a temporary WinINet proxy.
#>
param(
  [switch]$Firefox,
  [ValidateSet("DoH", "Proxy")][string]$Mode = "DoH",
  [string]$ProfilePath,
  [switch]$CheckChrome,
  [switch]$TempUserProxy,
  [ValidateRange(0, 2147483647)][int]$DurationSeconds = 0,
  [switch]$WaitForEnter,
  [switch]$RestoreUserProxy
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")
$unwrap = Join-Path $PSScriptRoot "unwrap-app.ps1"

if ($TempUserProxy -and $RestoreUserProxy) {
  throw "Choose either -TempUserProxy or -RestoreUserProxy."
}

if ($Firefox) {
  if (-not $ProfilePath) {
    $profiles = Join-Path $env:APPDATA "Mozilla\Firefox\Profiles"
    $candidates = @(Get-ChildItem -LiteralPath $profiles -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    $profile = $candidates | Where-Object { $_.Name -like "*.default-release" } | Select-Object -First 1
    if (-not $profile) {
      $profile = $candidates | Where-Object { $_.Name -like "*.default" } | Select-Object -First 1
    }
    if (-not $profile) { throw "Firefox profile not found. Pass -ProfilePath for the profile shown in about:profiles." }
    $ProfilePath = $profile.FullName
  }
  if (-not (Test-Path -LiteralPath $ProfilePath -PathType Container)) {
    throw "Firefox profile directory not found: $ProfilePath"
  }
  $ProfilePath = (Resolve-Path -LiteralPath $ProfilePath).ProviderPath
  $userJs = Join-Path $ProfilePath "user.js"
  $fileExists = Test-Path -LiteralPath $userJs -PathType Leaf
  $manifest = Read-WarpManifest
  $entry = $manifest.apps["firefox"]
  if (-not $entry) { $entry = @{} }
  $backup = $entry["browser"]
  if ($backup -and $backup.profilePath -ne $ProfilePath) {
    throw "Firefox is already configured for '$($backup.profilePath)'. Run unwrap-app.ps1 -Name firefox before switching profiles."
  }

  $content = if ($fileExists) { Remove-WarpFirefoxBlock ([IO.File]::ReadAllText($userJs)) } else { "" }
  $newline = if ($content.Contains("`n") -and -not $content.Contains("`r`n")) { "`n" } else { "`r`n" }
  if ($content.Length -gt 0 -and -not $content.EndsWith("`n")) { $content += $newline }
  $preferences = if ($Mode -eq "DoH") {
    'user_pref("network.trr.mode", 2);'
    'user_pref("network.trr.uri", "https://mozilla.cloudflare-dns.com/dns-query");'
  } else {
    'user_pref("network.proxy.type", 1);'
    'user_pref("network.proxy.http", "127.0.0.1");'
    'user_pref("network.proxy.http_port", 40001);'
    'user_pref("network.proxy.ssl", "127.0.0.1");'
    'user_pref("network.proxy.ssl_port", 40001);'
    'user_pref("network.proxy.no_proxies_on", "localhost, 127.0.0.1");'
  }
  $block = @("// >>> warp-app-router start") + $preferences + @("// <<< warp-app-router end", "")
  $entry["browser"] = @{
    profilePath = $ProfilePath
    mode = $Mode
    createdByWrapper = if ($backup) { $backup.createdByWrapper } else { -not $fileExists }
  }
  $manifest.apps["firefox"] = $entry
  Save-WarpManifest -Manifest $manifest
  Write-Utf8NoBom -Path $userJs -Content ($content + ($block -join $newline))
  Write-Output "Configured Firefox $Mode in '$userJs'. Restart Firefox to load the preferences."
}

if ($CheckChrome) {
  $dnsLocked = $false
  foreach ($hive in @("HKLM:", "HKCU:")) {
    $path = Join-Path $hive "SOFTWARE\Policies\Google\Chrome"
    if (-not (Test-Path -LiteralPath $path)) { continue }
    $policy = Get-ItemProperty -LiteralPath $path
    foreach ($name in @("DnsOverHttpsMode", "DnsOverHttpsTemplates", "ProxyMode", "ProxySettings")) {
      $value = $policy.PSObject.Properties[$name]
      if ($value) {
        Write-Output "$hive $name = $($value.Value)"
        if ($name -like "DnsOverHttps*") { $dnsLocked = $true }
      }
    }
  }
  if ($dnsLocked) {
    Write-Output "Chrome Secure DNS is locked by a Windows policy. Open chrome://settings/security to inspect the setting and chrome://policy for effective policy."
  } else {
    Write-Output "Chrome Secure DNS is unlocked by the inspected Windows policies. Open chrome://settings/security, enable Use secure DNS, and select Cloudflare (1.1.1.1) if available."
  }
}

if ($RestoreUserProxy) {
  & $unwrap -Name "user-proxy"
}

if ($TempUserProxy) {
  if (-not (Test-WarpReadyz)) { throw "WARP is unavailable. Start the proxy and verify /readyz before setting the user proxy." }
  $path = Get-WarpUserProxyRegistryPath
  $manifest = Read-WarpManifest
  if (-not $manifest.apps["user-proxy"] -or -not $manifest.apps["user-proxy"].userProxy) {
    $backup = @{}
    $registry = Get-Item -LiteralPath $path
    try {
      foreach ($name in @("ProxyEnable", "ProxyServer", "ProxyOverride")) {
        $exists = $registry.GetValueNames() -contains $name
        $backup[$name] = @{ exists = $exists }
        if ($exists) {
          $backup[$name].value = $registry.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
          $backup[$name].kind = $registry.GetValueKind($name).ToString()
        }
      }
    } finally {
      $registry.Dispose()
    }
    $manifest.apps["user-proxy"] = @{ userProxy = $backup }
    Save-WarpManifest -Manifest $manifest
  }

  $applied = $false
  try {
    New-ItemProperty -LiteralPath $path -Name "ProxyServer" -Value "127.0.0.1:40001" -PropertyType String -Force | Out-Null
    New-ItemProperty -LiteralPath $path -Name "ProxyOverride" -Value "<local>;localhost;127.0.0.1" -PropertyType String -Force | Out-Null
    New-ItemProperty -LiteralPath $path -Name "ProxyEnable" -Value 1 -PropertyType DWord -Force | Out-Null
    Invoke-WinInetSettingsRefresh
    $applied = $true
    Write-Output "Enabled the current user's WARP proxy for apps that use Windows proxy settings."
    if ($WaitForEnter) {
      [void](Read-Host "Complete the login, then press Enter to restore the previous user proxy")
    } elseif ($DurationSeconds -gt 0) {
      Start-Sleep -Seconds $DurationSeconds
    } else {
      Write-Output "Run configure-browser-warp.ps1 -RestoreUserProxy when finished."
    }
  } finally {
    if (-not $applied -or $WaitForEnter -or $DurationSeconds -gt 0) {
      & $unwrap -Name "user-proxy"
    }
  }
}
