$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

New-Item -ItemType Directory -Force ".t3" | Out-Null
$Log = Join-Path $RepoRoot ".t3\start-last.log"

Start-Transcript -Path $Log -Force | Out-Null
try {
  $Updates = Join-Path $RepoRoot ".t3\pool-updates"
  $History = Join-Path $Updates "releases.json"
  $BuildRoot = $RepoRoot
  if (Test-Path -LiteralPath $History) {
    $Release = (Get-Content -Raw -LiteralPath $History | ConvertFrom-Json)[0]
    if ($Release.id -notmatch '^\d{13}$' -or $Release.commit -notmatch '^[a-f0-9]{40}$') {
      throw "Invalid release record in $History"
    }
    $BuildRoot = Join-Path (Split-Path -Parent $RepoRoot) "t3-pool-$($Release.id)"
    $BuildSha = & git -C $BuildRoot rev-parse HEAD
    if ($LASTEXITCODE -ne 0 -or $BuildSha -ne $Release.commit) { throw "Verified checkout missing or changed. Try orbitdesk\rollback-pool.bat." }
    Write-Host "Starting verified build $BuildSha"
  }
  $MainCjs = Join-Path $BuildRoot "apps\desktop\dist-electron\main.cjs"
  if (-not (Test-Path -LiteralPath $MainCjs)) {
    if ($Release) { throw "Verified bundle missing. Try orbitdesk\rollback-pool.bat." }
    Write-Host "Desktop bundle not built yet; running pnpm run build:desktop..."
    & pnpm run build:desktop
    if ($LASTEXITCODE -ne 0) {
      throw "pnpm run build:desktop failed with exit code $LASTEXITCODE"
    }
  }

  $Port = 13873
  while ($Port -lt 13973) {
    try {
      $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
      $l.Start()
      $l.Stop()
      break
    } catch {
      $Port++
    }
  }
  if ($Port -eq 13973) { throw "No available pool port." }

  $HomeDir = Join-Path $RepoRoot ".t3\pool"
  $UserDataDir = Join-Path $HomeDir "userdata"
  $BundleDest = Join-Path $UserDataDir "pool-hub-bundle.json"
  if (-not (Test-Path -LiteralPath $BundleDest)) {
    Write-Host "No pool-hub-bundle.json found in $UserDataDir."
    $BundleSrc = (Read-Host "Path to pool-hub-bundle.json to seed (or press Enter to skip)").Trim('"')
    if ($BundleSrc) {
      if (-not (Test-Path -LiteralPath $BundleSrc)) {
        throw "Bundle file not found: $BundleSrc"
      }
      New-Item -ItemType Directory -Force -Path $UserDataDir | Out-Null
      Copy-Item -LiteralPath $BundleSrc -Destination $BundleDest -Force
      Write-Host "Copied bundle to $BundleDest"
    }
  }

  if ($Release) {
    $LastLaunch = Join-Path $Updates "last-launch.txt"
    $Database = Join-Path $UserDataDir "statev2.sqlite"
    if (!(Test-Path -LiteralPath $LastLaunch) -or (Get-Content -LiteralPath $LastLaunch -Raw).Trim() -ne $Release.id) {
      if (Test-Path -LiteralPath $Database) {
        $Snapshots = New-Item -ItemType Directory -Force (Join-Path $Updates "snapshots")
        $Snapshot = Join-Path $Snapshots.FullName ("before-" + $Release.id + "-" + (Get-Date -Format "yyyyMMdd-HHmmss-fff") + ".sqlite")
        # SQLite's online backup includes committed WAL pages even if the old build is open.
        & node --input-type=module -e "import {DatabaseSync,backup} from 'node:sqlite'; const db=new DatabaseSync(process.argv[1],{readOnly:true}); try { await backup(db,process.argv[2]) } finally { db.close() }" $Database "$Snapshot.tmp"
        if ($LASTEXITCODE -ne 0) { throw "Database snapshot failed. Launch cancelled." }
        Move-Item -LiteralPath "$Snapshot.tmp" -Destination $Snapshot
        Write-Host "Database backup saved to $Snapshot"
        Get-ChildItem -LiteralPath $Snapshots.FullName -Filter 'before-*.sqlite' -File |
          Sort-Object LastWriteTime -Descending | Select-Object -Skip 3 | Remove-Item -ErrorAction Continue
      }
      Set-Content -LiteralPath $LastLaunch -Value $Release.id -Encoding ascii
    }
    Set-Location -LiteralPath $BuildRoot
  }

  $env:T3CODE_HOME = $HomeDir
  $env:T3CODE_USER_DATA_DIR = Join-Path $HomeDir "desktop-userdata"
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
