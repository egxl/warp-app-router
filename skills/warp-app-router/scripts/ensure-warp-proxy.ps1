$ErrorActionPreference = "SilentlyContinue"
. (Join-Path $PSScriptRoot "common.ps1")

$dir = Get-WarpProxyDir
if (Test-WarpReadyz) { exit 0 }

$task = Find-WarpScheduledTask

if (Get-Process -Name "wireproxy" -ErrorAction SilentlyContinue) {
  if ($task) {
    try { Stop-ScheduledTask -TaskName $task.TaskName -ErrorAction SilentlyContinue } catch {}
  }
  Stop-Process -Name "wireproxy" -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 300
}

$startedTask = $false
if ($task) {
  try {
    Start-ScheduledTask -TaskName $task.TaskName -ErrorAction Stop
    $startedTask = $true
  } catch {
    $startedTask = $false
  }
}

if (-not $startedTask) {
  $wireproxyExe = Join-Path $dir "wireproxy.exe"
  $wireproxyConf = Join-Path $dir "wireproxy.conf"
  if ((Test-Path -LiteralPath $wireproxyExe) -and (Test-Path -LiteralPath $wireproxyConf)) {
    Start-Process -FilePath $wireproxyExe -ArgumentList "-c `"$wireproxyConf`" -i 127.0.0.1:40002 -s" -WorkingDirectory $dir -WindowStyle Hidden
  }
}

for ($i = 0; $i -lt 28; $i++) {
  if (Test-WarpReadyz) { exit 0 }
  Start-Sleep -Milliseconds 250
}

exit 1
