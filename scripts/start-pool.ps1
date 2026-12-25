$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

New-Item -ItemType Directory -Force ".t3" | Out-Null
$Log = Join-Path $RepoRoot ".t3\start-last.log"

Start-Transcript -Path $Log -Force | Out-Null
try {
  $MainCjs = Join-Path $RepoRoot "apps\desktop\dist-electron\main.cjs"
  if (-not (Test-Path -LiteralPath $MainCjs)) {
    Write-Host "Desktop bundle not built yet; running pnpm run build:desktop..."
    & pnpm run build:desktop
    if ($LASTEXITCODE -ne 0) {
      throw "pnpm run build:desktop failed with exit code $LASTEXITCODE"
    }
  }

  $Port = 13873
  while ($true) {
    try {
      $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
      $l.Start()
      $l.Stop()
      break
    } catch {
      $Port++
    }
  }

  $env:T3CODE_HOME = Join-Path $RepoRoot ".t3\pool"
  $env:T3CODE_USER_DATA_DIR = Join-Path $RepoRoot ".t3\pool\desktop-userdata"
  $env:T3CODE_DESKTOP_APP_USER_MODEL_ID = "com.t3tools.t3code.pool"
  $env:T3CODE_PORT = "$Port"

  Write-Host "Starting T3 Code Pool Desktop on port $Port (home: $env:T3CODE_HOME)..."
  & pnpm run start:desktop
  if ($LASTEXITCODE -ne 0) {
    throw "pnpm run start:desktop exited with code $LASTEXITCODE"
  }
} finally {
  Stop-Transcript | Out-Null
}
