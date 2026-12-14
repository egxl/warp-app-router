$ErrorActionPreference = "Stop"

function Assert-True {
  param([bool]$Condition, [string]$Message)
  if (-not $Condition) { throw $Message }
}

$repo = Split-Path -Parent $PSScriptRoot
$scripts = Join-Path $repo "skills\warp-app-router\scripts"
Assert-True ($PSVersionTable.PSVersion.Major -eq 5 -and $PSVersionTable.PSVersion.Minor -eq 1) "Run this suite with Windows PowerShell 5.1."
$files = @(Get-ChildItem -LiteralPath $scripts, $PSScriptRoot -Filter "*.ps1" -Recurse -File)
$files += Get-Item -LiteralPath (Join-Path $repo "install.ps1")
foreach ($file in $files) {
  $tokens = $null
  $parseErrors = $null
  [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$parseErrors)
  Assert-True ($parseErrors.Count -eq 0) ("AST errors in {0}: {1}" -f $file.FullName, ($parseErrors.Message -join "; "))
}
Write-Output "PASS PowerShell 5.1 AST parsing ($($files.Count) files)"

$root = Join-Path ([IO.Path]::GetFullPath($env:TEMP)) ("warp-router-test-" + [Guid]::NewGuid().ToString("N"))
$previousDir = $env:WARP_APP_ROUTER_DIR
$previousAppData = $env:APPDATA
$userPath = [Environment]::GetEnvironmentVariable("Path", "User")
$env:WARP_APP_ROUTER_DIR = Join-Path $root "runtime"
$env:APPDATA = Join-Path $root "appdata"

try {
  New-Item -ItemType Directory -Path $root | Out-Null
  . (Join-Path $scripts "common.ps1")
  Assert-True ((Get-WarpProxyDir) -eq $env:WARP_APP_ROUTER_DIR) "Runtime isolation override was ignored. No wrappers were run."
  $unwrap = Join-Path $scripts "unwrap-app.ps1"

  $fixtureExe = Join-Path $root "fixture.exe"
  Copy-Item -LiteralPath $env:ComSpec -Destination $fixtureExe
  $shortcutName = Split-Path -Leaf $root
  $lnk = Join-Path $root "$shortcutName.lnk"
  $shell = New-Object -ComObject WScript.Shell
  $shortcut = $shell.CreateShortcut($lnk)
  $shortcut.TargetPath = $fixtureExe
  $shortcut.Arguments = "/c exit 0"
  $shortcut.WorkingDirectory = $root
  $shortcut.IconLocation = "$fixtureExe,0"
  $shortcut.Save()
  $originalIcon = $shell.CreateShortcut($lnk).IconLocation

  & (Join-Path $scripts "wrap-gui-app.ps1") -Name "gui-test" -ExePath $fixtureExe -ShortcutFilter $shortcutName -ExtraShortcutPaths $lnk | Out-Null
  $wrapped = $shell.CreateShortcut($lnk)
  $backup = (Read-WarpManifest).apps["gui-test"].shortcuts
  Assert-True ($wrapped.TargetPath -eq (Join-Path $env:WINDIR "System32\wscript.exe") -and $wrapped.Arguments -like "*launch-app.vbs*gui-test*") "Shortcut was not wrapped."
  Assert-True ($backup.Count -eq 1 -and $backup[0].path -eq $lnk -and $backup[0].originalTarget -eq $fixtureExe) "Shortcut manifest backup is incorrect."
  & $unwrap -Name "gui-test" | Out-Null
  $restored = $shell.CreateShortcut($lnk)
  Assert-True ($restored.TargetPath -eq $fixtureExe -and $restored.Arguments -eq "/c exit 0" -and $restored.WorkingDirectory -eq $root -and $restored.IconLocation -eq $originalIcon) "Shortcut was not restored."
  Assert-True (-not (Read-WarpManifest).apps.ContainsKey("gui-test")) "GUI manifest entry was not removed."
  Write-Output "PASS GUI shortcut and manifest round trip"

  $wrapCli = Join-Path $scripts "wrap-cli.ps1"
  Assert-True ((Get-Command $wrapCli).Parameters.ContainsKey("SkipPathUpdate")) "CLI isolation switch is missing. The CLI wrapper was not run."
  $cmd = Join-Path $env:WARP_APP_ROUTER_DIR "bin\cli-test.cmd"
  $ps1 = Join-Path $env:WARP_APP_ROUTER_DIR "bin\cli-test.ps1"
  function Get-ExecutionPolicy { "Restricted" }
  & $wrapCli -Name "cli-test" -ExePath $fixtureExe -SkipPathUpdate -IncludePs1 | Out-Null
  Assert-True (Test-Path -LiteralPath $ps1 -PathType Leaf) "-IncludePs1 did not create the PowerShell shim."
  & $wrapCli -Name "cli-test" -ExePath $fixtureExe -SkipPathUpdate | Out-Null
  $cli = (Read-WarpManifest).apps["cli-test"].cli
  Assert-True ((Test-Path -LiteralPath $cmd -PathType Leaf) -and $cli.cmdPath -eq $cmd -and $cli.exe -eq $fixtureExe) "CMD shim or manifest entry is missing."
  Assert-True (($null -eq $cli.ps1Path) -and -not (Test-Path -LiteralPath $ps1)) "Restricted policy did not remove the stale PowerShell shim."
  function Get-ExecutionPolicy { "RemoteSigned" }
  & $wrapCli -Name "cli-test" -ExePath $fixtureExe -SkipPathUpdate | Out-Null
  Assert-True ((Test-Path -LiteralPath $ps1 -PathType Leaf) -and (Read-WarpManifest).apps["cli-test"].cli.ps1Path -eq $ps1) "RemoteSigned did not create and register the PowerShell shim."
  $tokens = $null
  $parseErrors = $null
  [void][System.Management.Automation.Language.Parser]::ParseFile($ps1, [ref]$tokens, [ref]$parseErrors)
  Assert-True ($parseErrors.Count -eq 0) "Generated PowerShell shim failed AST parsing."
  & $unwrap -Name "cli-test" | Out-Null
  Assert-True (-not (Test-Path -LiteralPath $cmd, $ps1 | Where-Object { $_ })) "A CLI shim was not removed."
  Assert-True (-not (Read-WarpManifest).apps.ContainsKey("cli-test")) "CLI manifest entry was not removed."
  Assert-True ([Environment]::GetEnvironmentVariable("Path", "User") -ceq $userPath) "User PATH changed."
  Write-Output "PASS CLI shims, execution policy, and manifest round trip"

  $settings = Join-Path $root "settings.json"
  Write-Utf8NoBom -Path $settings -Content @'
{
  // This JSONC fixture has one existing proxy key.
  "http.proxy": "http://original.example:8080",
  "editor.fontSize": 16
}
'@
  & (Join-Path $scripts "configure-vscode-proxy.ps1") -Name "code-test" -SettingsPath $settings | Out-Null
  $configured = Get-Content -LiteralPath $settings -Raw | ConvertFrom-Json
  Assert-True ($configured.'http.proxy' -eq "http://127.0.0.1:40001" -and $configured.'http.proxySupport' -eq "on") "VS Code proxy settings were not applied."
  & $unwrap -Name "code-test" | Out-Null
  $restored = Get-Content -LiteralPath $settings -Raw | ConvertFrom-Json
  Assert-True ($restored.'http.proxy' -eq "http://original.example:8080" -and -not $restored.PSObject.Properties['http.proxySupport'] -and $restored.'editor.fontSize' -eq 16) "VS Code settings were not restored."
  Assert-True (-not (Read-WarpManifest).apps.ContainsKey("code-test")) "VS Code manifest entry was not removed."
  Write-Output "PASS VS Code JSONC settings round trip"

  $browser = Join-Path $scripts "configure-browser-warp.ps1"
  $profile = Join-Path $root "fixture.default-release"
  New-Item -ItemType Directory -Path $profile | Out-Null
  $userJs = Join-Path $profile "user.js"
  $original = 'user_pref("browser.startup.page", 3);' + "`r`n"
  Write-Utf8NoBom -Path $userJs -Content $original
  & $browser -Firefox -ProfilePath $profile | Out-Null
  $doh = [IO.File]::ReadAllText($userJs)
  Assert-True ($doh.StartsWith($original) -and $doh.Contains('user_pref("network.trr.mode", 2);') -and $doh.Contains('https://mozilla.cloudflare-dns.com/dns-query')) "Firefox DoH preferences were not applied."
  & $browser -Firefox -ProfilePath $profile -Mode Proxy | Out-Null
  $proxied = [IO.File]::ReadAllText($userJs)
  $record = (Read-WarpManifest).apps["firefox"].browser
  Assert-True ($proxied.StartsWith($original) -and [regex]::Matches($proxied, '// >>> warp-app-router start').Count -eq 1 -and -not $proxied.Contains("network.trr.mode") -and $proxied.Contains('user_pref("network.proxy.ssl_port", 40001);')) "Firefox Proxy mode did not replace the DoH block."
  Assert-True ($record.profilePath -eq $profile -and $record.mode -eq "Proxy" -and -not $record.createdByWrapper) "Firefox manifest backup is incorrect."
  & $unwrap -Name "firefox" | Out-Null
  Assert-True ([IO.File]::ReadAllText($userJs) -ceq $original) "Firefox user preferences were not preserved."
  Remove-Item -LiteralPath $userJs
  & $browser -Firefox -ProfilePath $profile | Out-Null
  & $browser -Firefox -ProfilePath $profile -Mode Proxy | Out-Null
  Assert-True ((Read-WarpManifest).apps["firefox"].browser.createdByWrapper -eq $true) "Mode switch lost the Firefox file ownership flag."
  & $unwrap -Name "firefox" | Out-Null
  Assert-True (-not (Test-Path -LiteralPath $userJs) -and -not (Read-WarpManifest).apps.ContainsKey("firefox")) "Wrapper-created Firefox file or manifest entry was not removed."
  Write-Output "PASS Firefox mode switching and rollback"
} finally {
  $env:APPDATA = $previousAppData
  $env:WARP_APP_ROUTER_DIR = $previousDir
  $verifiedRoot = Join-Path ([IO.Path]::GetFullPath($env:TEMP)) (Split-Path -Leaf $root)
  if ($verifiedRoot -eq $root -and (Split-Path -Leaf $root) -match '^warp-router-test-[a-f0-9]{32}$' -and (Test-Path -LiteralPath $root)) {
    Remove-Item -LiteralPath $root -Recurse -Force
  }
}
