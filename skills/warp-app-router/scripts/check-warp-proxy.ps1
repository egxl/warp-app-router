. (Join-Path $PSScriptRoot "common.ps1")

Write-Output "=== Scheduled Task ==="
$task = Find-WarpScheduledTask
if ($task) {
  $task | Select-Object TaskName, State | Format-Table -AutoSize
} else {
  Write-Output "No wireproxy Scheduled Task found."
}

Write-Output "=== Process ==="
$proc = Get-Process wireproxy -ErrorAction SilentlyContinue
if ($proc) {
  $proc | Select-Object Id, ProcessName, StartTime | Format-Table -AutoSize
} else {
  Write-Output "wireproxy is not running."
}

Write-Output "=== Readyz (1.1.1.1 via WARP) ==="
curl.exe -i -sS --max-time 3 http://127.0.0.1:40002/readyz
Write-Output ""

Write-Output "=== WARP Trace via HTTP Proxy (127.0.0.1:40001) ==="
curl.exe -sS --max-time 8 -x http://127.0.0.1:40001 https://www.cloudflare.com/cdn-cgi/trace | Select-String "^(ip|colo|loc|warp)="

Write-Output "=== 1.1.1.1 DoH via Proxy ==="
curl.exe -sS --max-time 8 -x http://127.0.0.1:40001 -H "accept: application/dns-json" "https://1.1.1.1/dns-query?name=cloudflare.com&type=A"
Write-Output ""

Write-Output "=== Wrapped Apps (manifest.json) ==="
$manifest = Read-WarpManifest
$apps = $manifest["apps"]
if ($apps.Count -eq 0) {
  Write-Output "No apps recorded in $(Get-WarpManifestPath)."
} else {
  foreach ($name in ($apps.Keys | Sort-Object)) {
    $e = $apps[$name]
    $scCount = if ($e.ContainsKey("shortcuts") -and $e["shortcuts"]) { @($e["shortcuts"]).Count } else { 0 }
    $hasCli = [bool]($e.ContainsKey("cli") -and $e["cli"])
    $hasVs = [bool]($e.ContainsKey("vscode") -and $e["vscode"])
    Write-Output ("- {0}: exe={1} electron={2} shortcuts={3} cli={4} vscode={5}" -f $name, $e["exe"], $e["electron"], $scCount, $hasCli, $hasVs)
  }
}
