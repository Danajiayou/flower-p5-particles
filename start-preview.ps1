param(
  [int]$Port = 8765
)

$ErrorActionPreference = "Stop"
$scriptPath = Join-Path $PSScriptRoot "serve.ps1"
$pidFile = Join-Path $PSScriptRoot ".preview-server.pid"

if (Test-Path $pidFile) {
  $existingPid = Get-Content $pidFile -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($existingPid) {
    $process = Get-Process -Id ([int]$existingPid) -ErrorAction SilentlyContinue
    if ($process) {
      Write-Host "Preview already running at http://127.0.0.1:$Port/"
      exit 0
    }
  }

  Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
}

$argumentString = "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`" -Port $Port"

$psi = [System.Diagnostics.ProcessStartInfo]::new()
$psi.FileName = "C:\WINDOWS\System32\WindowsPowerShell\v1.0\powershell.exe"
$psi.Arguments = $argumentString
$psi.WorkingDirectory = $PSScriptRoot
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true

$process = [System.Diagnostics.Process]::Start($psi)

Write-Host "Started preview server. pid=$($process.Id) url=http://127.0.0.1:$Port/"
