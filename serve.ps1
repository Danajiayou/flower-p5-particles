param(
  [int]$Port = 8765,
  [string]$Root = $PSScriptRoot
)

$ErrorActionPreference = "Stop"

$rootPath = [System.IO.Path]::GetFullPath($Root)
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
$logFile = Join-Path $rootPath ".preview-server.log"

$mimeTypes = @{
  ".css"  = "text/css; charset=utf-8"
  ".gif"  = "image/gif"
  ".html" = "text/html; charset=utf-8"
  ".jpg"  = "image/jpeg"
  ".js"   = "application/javascript; charset=utf-8"
  ".json" = "application/json; charset=utf-8"
  ".mjs"  = "application/javascript; charset=utf-8"
  ".mp4"  = "video/mp4"
  ".png"  = "image/png"
  ".svg"  = "image/svg+xml"
  ".txt"  = "text/plain; charset=utf-8"
  ".webp" = "image/webp"
}

$pidFile = Join-Path $rootPath ".preview-server.pid"
[System.IO.File]::WriteAllText($pidFile, $PID.ToString())

function Write-PreviewLog {
  param([string]$Message)
  $timestamp = [DateTime]::Now.ToString("yyyy-MM-dd HH:mm:ss.fff")
  Add-Content -LiteralPath $logFile -Value "[$timestamp] $Message"
}

function Write-HttpResponse {
  param(
    [System.IO.Stream]$Stream,
    [int]$StatusCode,
    [string]$StatusText,
    [byte[]]$Body,
    [string]$ContentType = "text/plain; charset=utf-8"
  )

  $headerLines = @(
    "HTTP/1.1 $StatusCode $StatusText",
    "Content-Type: $ContentType",
    "Content-Length: $($Body.Length)",
    "Cache-Control: no-store, no-cache, must-revalidate",
    "Connection: close",
    ""
  )

  $headerBytes = [System.Text.Encoding]::ASCII.GetBytes(($headerLines -join "`r`n") + "`r`n")
  $Stream.Write($headerBytes, 0, $headerBytes.Length)
  if ($Body.Length -gt 0) {
    $Stream.Write($Body, 0, $Body.Length)
  }
  $Stream.Flush()
}

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)

try {
  Write-PreviewLog "Starting preview server. port=$Port root=$rootPath pid=$PID"
  $listener.Start()
  Write-PreviewLog "Preview server running."
  Write-Host "Preview server running at http://127.0.0.1:$Port/"

  while ($true) {
    $client = $listener.AcceptTcpClient()

    try {
      $stream = $client.GetStream()
      $reader = [System.IO.StreamReader]::new($stream, [System.Text.Encoding]::ASCII, $false, 1024, $true)
      $requestLine = $reader.ReadLine()

      if ([string]::IsNullOrWhiteSpace($requestLine)) {
        $emptyBody = [System.Text.Encoding]::UTF8.GetBytes("")
        Write-HttpResponse -Stream $stream -StatusCode 400 -StatusText "Bad Request" -Body $emptyBody
        continue
      }

      while ($true) {
        $headerLine = $reader.ReadLine()
        if ([string]::IsNullOrEmpty($headerLine)) {
          break
        }
      }

      $parts = $requestLine.Split(" ")
      if ($parts.Length -lt 2) {
        $badBody = [System.Text.Encoding]::UTF8.GetBytes("400 Bad Request")
        Write-HttpResponse -Stream $stream -StatusCode 400 -StatusText "Bad Request" -Body $badBody
        continue
      }

      $method = $parts[0].ToUpperInvariant()
      $rawPath = $parts[1]

      if ($method -ne "GET" -and $method -ne "HEAD") {
        $methodBody = [System.Text.Encoding]::UTF8.GetBytes("405 Method Not Allowed")
        Write-HttpResponse -Stream $stream -StatusCode 405 -StatusText "Method Not Allowed" -Body $methodBody
        continue
      }

      $relativePath = [System.Uri]::UnescapeDataString(($rawPath.Split("?")[0]).TrimStart("/"))
      if ([string]::IsNullOrWhiteSpace($relativePath)) {
        $relativePath = "index.html"
      }

      $candidatePath = Join-Path $rootPath $relativePath
      $fullPath = [System.IO.Path]::GetFullPath($candidatePath)

      if (-not $fullPath.StartsWith($rootPath, [System.StringComparison]::OrdinalIgnoreCase)) {
        $body = [System.Text.Encoding]::UTF8.GetBytes("403 Forbidden")
        Write-HttpResponse -Stream $stream -StatusCode 403 -StatusText "Forbidden" -Body $body
        continue
      }

      if ((Test-Path $fullPath) -and (Get-Item $fullPath).PSIsContainer) {
        $fullPath = Join-Path $fullPath "index.html"
      }

      if (-not (Test-Path $fullPath)) {
        $body = [System.Text.Encoding]::UTF8.GetBytes("404 Not Found")
        Write-HttpResponse -Stream $stream -StatusCode 404 -StatusText "Not Found" -Body $body
        continue
      }

      $extension = [System.IO.Path]::GetExtension($fullPath).ToLowerInvariant()
      $contentType = $mimeTypes[$extension]
      if (-not $contentType) {
        $contentType = "application/octet-stream"
      }

      $bytes = if ($method -eq "HEAD") { [System.Text.Encoding]::UTF8.GetBytes("") } else { [System.IO.File]::ReadAllBytes($fullPath) }
      Write-HttpResponse -Stream $stream -StatusCode 200 -StatusText "OK" -Body $bytes -ContentType $contentType
    } catch {
      Write-PreviewLog "Request handling error: $($_.Exception.Message)"
      $body = [System.Text.Encoding]::UTF8.GetBytes("500 Internal Server Error")
      if ($stream) {
        Write-HttpResponse -Stream $stream -StatusCode 500 -StatusText "Internal Server Error" -Body $body
      }
    } finally {
      if ($reader) {
        $reader.Dispose()
      }
      if ($stream) {
        $stream.Dispose()
      }
      $client.Close()
    }
  }
} finally {
  Write-PreviewLog "Preview server stopping."
  if ($listener) {
    $listener.Stop()
  }

  if (Test-Path $pidFile) {
    Remove-Item -LiteralPath $pidFile -Force
  }
}
