<#
.SYNOPSIS
  Wraps a Windows GUI or Electron/Chromium app's shortcuts to launch via the shared WARP proxy.
#>
param(
  [Parameter(Mandatory = $true)][string]$Name,
  [Parameter(Mandatory = $true)][string]$ExePath,
  [string]$ShortcutFilter,
  [switch]$Electron,
  [string]$WorkingDirectory,
  [switch]$CreateShortcut,
  [string[]]$ExtraShortcutPaths,
  [string[]]$ExtraArgs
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
$workingDir = if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) { $WorkingDirectory } else { Split-Path -Path $resolvedExe -Parent }

$dir = Get-WarpProxyDir
New-Item -ItemType Directory -Path $dir -Force | Out-Null
foreach ($file in @("common.ps1", "launch-app.ps1", "launch-app.vbs")) {
  $dest = Join-Path $dir $file
  if (-not (Test-Path -LiteralPath $dest)) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination $dest -Force
  }
}

$vbsPath = Join-Path $dir "launch-app.vbs"
$wscriptPath = Join-Path $env:WINDIR "System32\wscript.exe"
$shell = New-Object -ComObject WScript.Shell

$searchRoots = @(
  [Environment]::GetFolderPath("Desktop"),
  [Environment]::GetFolderPath("StartMenu"),
  (Join-Path $env:APPDATA "Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar")
)

$candidateFiles = New-Object System.Collections.Generic.List[string]
foreach ($root in $searchRoots) {
  if ($root -and (Test-Path -LiteralPath $root)) {
    Get-ChildItem -LiteralPath $root -Filter "*.lnk" -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object {
      $candidateFiles.Add($_.FullName)
    }
  }
}

if ($ExtraShortcutPaths) {
  foreach ($extra in $ExtraShortcutPaths) {
    if (Test-Path -LiteralPath $extra -PathType Container) {
      Get-ChildItem -LiteralPath $extra -Filter "*.lnk" -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object {
        $candidateFiles.Add($_.FullName)
      }
    } elseif (Test-Path -LiteralPath $extra -PathType Leaf) {
      $candidateFiles.Add((Resolve-Path -LiteralPath $extra).Path)
    }
  }
}

$uniqueCandidates = $candidateFiles | Select-Object -Unique
$matchedShortcuts = New-Object System.Collections.Generic.List[object]

foreach ($lnkPath in $uniqueCandidates) {
  if ($ShortcutFilter) {
    $base = [System.IO.Path]::GetFileNameWithoutExtension($lnkPath)
    if ($base -notlike "*$ShortcutFilter*") { continue }
  }
  try {
    $sc = $shell.CreateShortcut($lnkPath)
  } catch {
    continue
  }
  $target = [string]$sc.TargetPath
  $scArgs = [string]$sc.Arguments
  $isExeMatch = ($target -ieq $resolvedExe)
  $isAlreadyWrapped = (($target -ieq $wscriptPath) -and ($scArgs -like "*launch-app.vbs*" -and $scArgs -match "(^|\s)$([regex]::Escape($Name))(\s|$)"))
  if ($isExeMatch -or $isAlreadyWrapped) {
    $matchedShortcuts.Add([pscustomobject]@{
      Path = $lnkPath
      Shortcut = $sc
      AlreadyWrapped = $isAlreadyWrapped
    })
  }
}

$manifest = Read-WarpManifest
$apps = $manifest["apps"]
$appEntry = if ($apps.ContainsKey($Name)) { $apps[$Name] } else { @{} }

$existingBackups = @{}
if ($appEntry.ContainsKey("shortcuts") -and $appEntry["shortcuts"]) {
  foreach ($b in @($appEntry["shortcuts"])) {
    if ($b -and $b["path"]) {
      $existingBackups[$b["path"]] = $b
    }
  }
}

if ($matchedShortcuts.Count -eq 0 -and $CreateShortcut) {
  $desktopLnk = Join-Path ([Environment]::GetFolderPath("Desktop")) "$Name.lnk"
  $sc = $shell.CreateShortcut($desktopLnk)
  $matchedShortcuts.Add([pscustomobject]@{
    Path = $desktopLnk
    Shortcut = $sc
    AlreadyWrapped = $false
    CreatedNew = $true
  })
}

foreach ($item in $matchedShortcuts) {
  $lnkPath = $item.Path
  $sc = $item.Shortcut
  $createdNew = [bool]($item.PSObject.Properties["CreatedNew"] -and $item.CreatedNew)

  if (-not $existingBackups.ContainsKey($lnkPath)) {
    if ($item.AlreadyWrapped) {
      $existingBackups[$lnkPath] = @{
        path = $lnkPath
        originalTarget = $resolvedExe
        originalArguments = ""
        originalWorkingDirectory = $workingDir
        originalIconLocation = "$resolvedExe,0"
        createdByWrapper = $false
      }
    } else {
      $existingBackups[$lnkPath] = @{
        path = $lnkPath
        originalTarget = [string]$sc.TargetPath
        originalArguments = [string]$sc.Arguments
        originalWorkingDirectory = [string]$sc.WorkingDirectory
        originalIconLocation = [string]$sc.IconLocation
        createdByWrapper = $createdNew
      }
    }
  }

  $backup = $existingBackups[$lnkPath]
  $origIcon = [string]$backup["originalIconLocation"]
  $iconToUse = if ([string]::IsNullOrWhiteSpace($origIcon) -or $origIcon.Trim() -eq ",0") { "$resolvedExe,0" } else { $origIcon }

  $origArgs = [string]$backup["originalArguments"]
  $newArgs = "`"$vbsPath`" $Name"
  if (-not [string]::IsNullOrWhiteSpace($origArgs)) {
    $newArgs = "$newArgs $origArgs"
  }

  $sc.TargetPath = $wscriptPath
  $sc.Arguments = $newArgs
  $sc.WorkingDirectory = $workingDir
  $sc.IconLocation = $iconToUse
  $sc.Save()
  Write-Output "Wrapped shortcut: $lnkPath"
}

$appEntry["exe"] = $resolvedExe
$appEntry["workingDir"] = $workingDir
$appEntry["electron"] = [bool]$Electron
$appEntry["extraArgs"] = if ($ExtraArgs) { @($ExtraArgs) } else { @() }
$appEntry["shortcuts"] = @($existingBackups.Values)

$apps[$Name] = $appEntry
$manifest["apps"] = $apps
Save-WarpManifest -Manifest $manifest

if ($matchedShortcuts.Count -eq 0) {
  Write-Warning "Registered '$Name' in manifest.json, but no matching .lnk shortcuts were found. Pass -CreateShortcut or -ShortcutFilter if needed."
} else {
  Write-Output "Registered '$Name' in $(Get-WarpManifestPath) ($($matchedShortcuts.Count) shortcut(s) updated)."
}
