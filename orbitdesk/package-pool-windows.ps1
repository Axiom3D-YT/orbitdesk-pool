[CmdletBinding()]
param(
  [string]$BuildVersion,
  [string]$OutputDir = "dist-pool",
  [string]$ProductName = "OrbitDesk Pool",
  [string]$ZipName = "OrbitDesk-Pool-win-x64.zip",
  [string]$WslRuntime,
  [switch]$Signed,
  [switch]$KeepStage
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$RepoRoot = Split-Path -Parent $PSScriptRoot
$RustTarget = "x86_64-pc-windows-msvc"

function Assert-PathExists {
  param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)][string]$Description
  )
  if (-not (Test-Path -LiteralPath $Path)) {
    throw "Missing $Description at '$Path'."
  }
}

function Resolve-EffectiveVersion {
  param(
    [string]$ExplicitVersion,
    [string]$ServerManifestVersion
  )
  if ($ExplicitVersion) {
    return $ExplicitVersion.Trim()
  }
  $gitCmd = Get-Command git -ErrorAction SilentlyContinue
  if ($gitCmd) {
    $releaseFiles = @(
      "apps/server/package.json",
      "apps/desktop/package.json",
      "apps/web/package.json",
      "packages/contracts/package.json"
    )
    & git -C $RepoRoot diff --quiet HEAD -- @releaseFiles 2>$null
    if ($LASTEXITCODE -eq 0) {
      $tags = @(& git -C $RepoRoot tag --points-at HEAD 2>$null | Where-Object { $_ -match '^v\d+\.\d+\.\d+$' })
      if ($LASTEXITCODE -eq 0 -and $tags.Count -eq 1) {
        return $tags[0].Substring(1)
      }
    }
  }
  return $ServerManifestVersion
}

function Resolve-SevenZipPath {
  $cmd = Get-Command 7z -ErrorAction SilentlyContinue
  if ($cmd) {
    return $cmd.Source
  }
  foreach ($candidate in @(
    (Join-Path $env:ProgramFiles "7-Zip\7z.exe"),
    (Join-Path ${env:ProgramFiles(x86)} "7-Zip\7z.exe")
  )) {
    if ($candidate -and (Test-Path -LiteralPath $candidate)) {
      return $candidate
    }
  }
  return $null
}

Push-Location $RepoRoot
$SavedEnv = @{
  PATH = $env:PATH
  T3CODE_DESKTOP_REUSE_RESOURCE_MONITOR = $env:T3CODE_DESKTOP_REUSE_RESOURCE_MONITOR
  T3CODE_DESKTOP_UNTRUSTED_BUNDLE = $env:T3CODE_DESKTOP_UNTRUSTED_BUNDLE
  GITHUB_REPOSITORY = $env:GITHUB_REPOSITORY
  T3CODE_DESKTOP_UPDATE_REPOSITORY = $env:T3CODE_DESKTOP_UPDATE_REPOSITORY
}
$StageOutDir = $null
$TempZipPath = $null

try {
  # Ensure Windows System32 tools (such as bsdtar) precede Git usr/bin if Git Bash injected it.
  $System32 = Join-Path $env:SystemRoot "System32"
  if (Test-Path -LiteralPath $System32) {
    $tarCmd = Get-Command tar -ErrorAction SilentlyContinue
    if ($tarCmd -and $tarCmd.Source -notlike "$System32*") {
      $env:PATH = "$System32;$env:PATH"
    }
  }

  # Ensure vp is resolvable when CI ran pnpm without setup-vp.
  if (-not (Get-Command vp -ErrorAction SilentlyContinue)) {
    $VitePlusBin = Join-Path $env:USERPROFILE ".vite-plus\bin"
    $LocalBin = Join-Path $RepoRoot "node_modules\.bin"
    if (Test-Path -LiteralPath (Join-Path $VitePlusBin "vp.exe")) {
      $env:PATH = "$VitePlusBin;$env:PATH"
    } elseif (Test-Path -LiteralPath $LocalBin) {
      $env:PATH = "$LocalBin;$env:PATH"
    }
  }

  if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
    throw "Node.js ('node') is required on PATH."
  }
  if (-not (Get-Command vp -ErrorAction SilentlyContinue)) {
    throw "Vite+ ('vp') is required on PATH or in node_modules\.bin."
  }

  # Validate prebuilt desktop/server/web outputs from `pnpm run build:desktop`.
  Assert-PathExists -Path (Join-Path $RepoRoot "apps\desktop\dist-electron\boot.cjs") -Description "desktop main bundle (run 'pnpm run build:desktop' first)"
  Assert-PathExists -Path (Join-Path $RepoRoot "apps\desktop\dist-electron\main.cjs") -Description "desktop main bundle (run 'pnpm run build:desktop' first)"
  Assert-PathExists -Path (Join-Path $RepoRoot "apps\desktop\dist-electron\serverCompileCache.cjs") -Description "desktop compile cache helper (run 'pnpm run build:desktop' first)"
  Assert-PathExists -Path (Join-Path $RepoRoot "apps\desktop\resources") -Description "desktop resources directory"
  Assert-PathExists -Path (Join-Path $RepoRoot "apps\server\dist\bin.mjs") -Description "server bundle (run 'pnpm run build:desktop' first)"
  Assert-PathExists -Path (Join-Path $RepoRoot "apps\server\dist\client\index.html") -Description "bundled web client (run 'pnpm run build:desktop' first)"

  $serverSourceMaps = @(Get-ChildItem -LiteralPath (Join-Path $RepoRoot "apps\server\dist") -Filter "*.mjs.map" -File)
  if ($serverSourceMaps.Count -eq 0) {
    throw "Missing server source maps (*.mjs.map) in apps\server\dist; run 'pnpm run build:desktop' first."
  }

  Assert-PathExists -Path (Join-Path $RepoRoot "assets\prod\t3-black-windows.ico") -Description "Windows production icon"
  foreach ($webAsset in @(
    "t3-black-web-favicon.ico",
    "t3-black-web-favicon-16x16.png",
    "t3-black-web-favicon-32x32.png",
    "t3-black-web-apple-touch-180.png",
    "t3-black-web-icon-192x192.png",
    "t3-black-web-icon-512x512.png"
  )) {
    Assert-PathExists -Path (Join-Path $RepoRoot "assets\prod\$webAsset") -Description "production web icon asset ($webAsset)"
  }

  # Verify branding transform produced the expected productName and non-nightly version.
  $DesktopManifestPath = Join-Path $RepoRoot "apps\desktop\package.json"
  $ServerManifestPath = Join-Path $RepoRoot "apps\server\package.json"
  $DesktopManifest = Get-Content -LiteralPath $DesktopManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
  $ServerManifest = Get-Content -LiteralPath $ServerManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json

  $ActualProductName = if ($null -ne $DesktopManifest.PSObject.Properties["productName"]) { [string]$DesktopManifest.productName } else { "" }
  if ($ActualProductName -ne $ProductName) {
    throw "Expected apps\desktop\package.json productName to be '$ProductName', got '$ActualProductName'. Ensure prebuild branding transformation has been applied."
  }

  $EffectiveVersion = Resolve-EffectiveVersion -ExplicitVersion $BuildVersion -ServerManifestVersion ([string]$ServerManifest.version)
  if ($EffectiveVersion -match '-nightly\.\d{8}\.\d+$') {
    throw "Version '$EffectiveVersion' resolves to the nightly channel in scripts/build-desktop-artifact.ts, which overrides productName to 'T3 Code (Nightly)' instead of '$ProductName'."
  }

  # Build t3-resource-monitor.exe explicitly with Cargo so build-desktop-artifact.ts can reuse it
  # and skip the Visual Studio Spectre library preflight check that windows-latest does not satisfy.
  $ResourceMonitorManifest = Join-Path $RepoRoot "native\resource-monitor\Cargo.toml"
  $ResourceMonitorExe = Join-Path $RepoRoot "native\resource-monitor\target\$RustTarget\release\t3-resource-monitor.exe"
  $CargoCmd = Get-Command cargo -ErrorAction SilentlyContinue
  if ($CargoCmd) {
    $RustupCmd = Get-Command rustup -ErrorAction SilentlyContinue
    if ($RustupCmd) {
      $installedTargets = @(& rustup target list --installed)
      if ($LASTEXITCODE -ne 0) {
        throw "rustup target list --installed failed with exit code $LASTEXITCODE."
      }
      if ($installedTargets -notcontains $RustTarget) {
        throw "Rust target '$RustTarget' is not installed. Run: rustup target add $RustTarget"
      }
    }
    Write-Host "[package-pool-windows] Building resource monitor ($RustTarget)..."
    & cargo build --locked --release --manifest-path $ResourceMonitorManifest --target $RustTarget
    if ($LASTEXITCODE -ne 0) {
      throw "cargo build for resource-monitor failed with exit code $LASTEXITCODE."
    }
  } elseif (-not (Test-Path -LiteralPath $ResourceMonitorExe)) {
    throw "Rust 'cargo' is not on PATH and prebuilt resource monitor is missing at '$ResourceMonitorExe'."
  }
  Assert-PathExists -Path $ResourceMonitorExe -Description "resource monitor binary"

  $ResolvedOutputDir = if ([System.IO.Path]::IsPathRooted($OutputDir)) {
    $OutputDir
  } else {
    Join-Path $RepoRoot $OutputDir
  }
  $UnpackedDir = Join-Path $ResolvedOutputDir "unpacked"
  $ZipPath = Join-Path $ResolvedOutputDir $ZipName
  $StageOutDir = Join-Path $ResolvedOutputDir (".stage-win-x64-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))

  New-Item -ItemType Directory -Force -Path $ResolvedOutputDir | Out-Null
  New-Item -ItemType Directory -Force -Path $StageOutDir | Out-Null
  if (Test-Path -LiteralPath $UnpackedDir) {
    Remove-Item -LiteralPath $UnpackedDir -Recurse -Force
  }
  if (Test-Path -LiteralPath $ZipPath) {
    Remove-Item -LiteralPath $ZipPath -Force
  }

  $env:T3CODE_DESKTOP_REUSE_RESOURCE_MONITOR = "true"
  # Native Windows builds trigger prepare-server-compile-cache.cjs (~280 files), which exceeds
  # WINDOWS_PACKAGED_PAYLOAD_FILE_LIMIT (90) tuned for Linux cross-builds. Skipping compile cache
  # here matches official Windows releases; verify-windows-desktop-artifact.ts below re-runs the
  # bundle self-check that T3CODE_DESKTOP_UNTRUSTED_BUNDLE also skipped.
  $env:T3CODE_DESKTOP_UNTRUSTED_BUNDLE = "true"
  # Portable ZIP builds must not infer a GitHub updater feed from CI GITHUB_REPOSITORY.
  Remove-Item Env:GITHUB_REPOSITORY -ErrorAction SilentlyContinue
  Remove-Item Env:T3CODE_DESKTOP_UPDATE_REPOSITORY -ErrorAction SilentlyContinue

  $BuilderArgs = @(
    (Join-Path $RepoRoot "scripts\build-desktop-artifact.ts"),
    "--platform", "win",
    "--arch", "x64",
    "--target", "dir",
    "--skip-build",
    "--output-dir", $StageOutDir,
    "--verbose"
  )
  if ($BuildVersion) {
    $BuilderArgs += @("--build-version", $BuildVersion)
  }
  if ($WslRuntime) {
    $BuilderArgs += @("--wsl-runtime", $WslRuntime)
  }
  if ($Signed) {
    $BuilderArgs += "--signed"
  }
  if ($KeepStage) {
    $BuilderArgs += "--keep-stage"
  }

  Write-Host "[package-pool-windows] Packaging '$ProductName' ($EffectiveVersion, win-x64)..."
  & node @BuilderArgs
  if ($LASTEXITCODE -ne 0) {
    throw "scripts/build-desktop-artifact.ts failed with exit code $LASTEXITCODE."
  }

  $StageUnpackedDir = Join-Path $StageOutDir "win-unpacked"
  Assert-PathExists -Path $StageUnpackedDir -Description "electron-builder win-unpacked directory"
  Assert-PathExists -Path (Join-Path $StageUnpackedDir "$ProductName.exe") -Description "packaged executable ($ProductName.exe)"

  Move-Item -LiteralPath $StageUnpackedDir -Destination $UnpackedDir

  $ExpectedExePath = Join-Path $UnpackedDir "$ProductName.exe"
  Assert-PathExists -Path $ExpectedExePath -Description "unpacked executable ($ProductName.exe)"
  Assert-PathExists -Path (Join-Path $UnpackedDir "resources\server.asar") -Description "packaged server.asar"
  Assert-PathExists -Path (Join-Path $UnpackedDir "resources\resource-monitor\t3-resource-monitor.exe") -Description "packaged resource monitor"

  Remove-Item Env:T3CODE_DESKTOP_UNTRUSTED_BUNDLE -ErrorAction SilentlyContinue
  Write-Host "[package-pool-windows] Verifying packaged Windows runtime and self-contained server bundle..."
  & node (Join-Path $RepoRoot "scripts\verify-windows-desktop-artifact.ts") `
    --app-dir $UnpackedDir `
    --arch x64 `
    --build-version $EffectiveVersion `
    --verbose
  if ($LASTEXITCODE -ne 0) {
    throw "scripts/verify-windows-desktop-artifact.ts failed with exit code $LASTEXITCODE."
  }

  $TempZipPath = "$ZipPath.tmp"
  if (Test-Path -LiteralPath $TempZipPath) {
    Remove-Item -LiteralPath $TempZipPath -Force
  }

  Write-Host "[package-pool-windows] Creating portable ZIP '$ZipPath'..."
  $SevenZip = Resolve-SevenZipPath
  if ($SevenZip) {
    & $SevenZip a -tzip -mx=5 -bso0 -bsp0 $TempZipPath "$UnpackedDir\*"
    if ($LASTEXITCODE -ne 0) {
      throw "7z failed to create '$TempZipPath' with exit code $LASTEXITCODE."
    }
  } else {
    $TarExe = Join-Path $System32 "tar.exe"
    Assert-PathExists -Path $TarExe -Description "Windows tar.exe"
    $Entries = @(Get-ChildItem -LiteralPath $UnpackedDir -Force | ForEach-Object { $_.Name })
    if ($Entries.Count -eq 0) {
      throw "Unpacked directory '$UnpackedDir' is empty."
    }
    & $TarExe -a -c -f $TempZipPath -C $UnpackedDir -- @Entries
    if ($LASTEXITCODE -ne 0) {
      throw "tar.exe failed to create '$TempZipPath' with exit code $LASTEXITCODE."
    }
  }

  Move-Item -LiteralPath $TempZipPath -Destination $ZipPath -Force
  Assert-PathExists -Path $ZipPath -Description "portable ZIP archive"

  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $ZipArchive = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
  try {
    $EntryNames = @($ZipArchive.Entries | ForEach-Object { $_.FullName -replace '\\', '/' })
    if ($EntryNames -notcontains "$ProductName.exe") {
      throw "Portable ZIP '$ZipPath' is missing root entry '$ProductName.exe'."
    }
    if ($EntryNames -notcontains "resources/server.asar") {
      throw "Portable ZIP '$ZipPath' is missing 'resources/server.asar'."
    }
  } finally {
    $ZipArchive.Dispose()
  }

  $ZipSizeMb = [Math]::Round((Get-Item -LiteralPath $ZipPath).Length / 1MB, 2)
  Write-Host "[package-pool-windows] Created '$ZipPath' ($ZipSizeMb MB)."
  Write-Host "[package-pool-windows] Extracted smoke-test executable: '$ExpectedExePath'."
} finally {
  if ($TempZipPath -and (Test-Path -LiteralPath $TempZipPath)) {
    Remove-Item -LiteralPath $TempZipPath -Force -ErrorAction SilentlyContinue
  }
  if ($StageOutDir -and (Test-Path -LiteralPath $StageOutDir)) {
    Remove-Item -LiteralPath $StageOutDir -Recurse -Force -ErrorAction SilentlyContinue
  }
  foreach ($key in $SavedEnv.Keys) {
    if ($null -eq $SavedEnv[$key]) {
      Remove-Item "Env:$key" -ErrorAction SilentlyContinue
    } else {
      Set-Item "Env:$key" -Value $SavedEnv[$key]
    }
  }
  Pop-Location
}
