param(
  [int]$Port = 8765
)

$ErrorActionPreference = "Stop"
$pidFile = Join-Path $PSScriptRoot ".preview-server.pid"

if (-not (Test-Path $pidFile)) {
  Write-Host "No preview server pid file found for port $Port."
  exit 0
}

$existingPid = Get-Content $pidFile | Select-Object -First 1
if ($existingPid) {
  $process = Get-Process -Id ([int]$existingPid) -ErrorAction SilentlyContinue
  if ($process) {
    Stop-Process -Id $process.Id -Force
    Write-Host "Stopped preview server. pid=$existingPid"
  } else {
    Write-Host "Preview server process already stopped."
  }
}

Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
