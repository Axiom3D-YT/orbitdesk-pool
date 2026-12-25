param(
  [string]$BundlePath,
  [string]$BaseDir = "$PWD\.t3\recovery-test",
  [int]$Port = 13973,
  [switch]$Clean,
  [switch]$ServerOnly
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

if (-not $BundlePath) {
  $BundlePath = (Read-Host "Path to pool-hub-bundle.json").Trim('"')
} else {
  $BundlePath = $BundlePath.Trim('"')
}

if (-not (Test-Path -LiteralPath $BundlePath)) {
  throw "Bundle file not found: $BundlePath"
}

if ($Clean -and (Test-Path -LiteralPath $BaseDir)) {
  Write-Host "Cleaning $BaseDir..."
  Remove-Item -Recurse -Force -LiteralPath $BaseDir
}

$UserDataDir = Join-Path $BaseDir "userdata"
New-Item -ItemType Directory -Force -Path $UserDataDir | Out-Null
Copy-Item -LiteralPath $BundlePath -Destination (Join-Path $UserDataDir "pool-hub-bundle.json") -Force

while ($true) {
  try {
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
    $listener.Start()
    $listener.Stop()
    break
  } catch {
    $Port++
  }
}

Write-Host ""
Write-Host "Seeded bundle into: $UserDataDir\pool-hub-bundle.json"
Write-Host "Next in T3 Code: Settings -> Providers -> Account Pools -> Pool sync"
Write-Host "  1. Set Mode to Hub (server)"
Write-Host "  2. Enter your Sync token and Vault passphrase"
Write-Host "  3. Turn on Pool sync and click Pull vault"
Write-Host ""

if ($ServerOnly) {
  Write-Host "Starting T3 Code server on port $Port (base-dir: $BaseDir)..."
  node apps/server/dist/bin.mjs --base-dir $BaseDir --port $Port
} else {
  $env:T3CODE_HOME = $BaseDir
  $env:T3CODE_USER_DATA_DIR = Join-Path $BaseDir "desktop-userdata"
  $env:T3CODE_DESKTOP_APP_USER_MODEL_ID = "com.t3tools.t3code.recovery-test"
  $env:T3CODE_PORT = "$Port"
  Write-Host "Starting Windows Desktop app on port $Port (base-dir: $BaseDir)..."
  pnpm run start:desktop
}
