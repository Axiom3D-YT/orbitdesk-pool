<#
.SYNOPSIS
  Download, verify, and launch OrbitDesk Pool desktop releases on Windows.

.DESCRIPTION
  Fetches the latest non-draft successful prerelease with tag prefix "orbitdesk-"
  from Axiom3D-YT/orbitdesk-pool via the GitHub Releases API, verifies
  OrbitDesk-Pool-win-x64.zip against SHA256SUMS, safely extracts it into
  .t3\desktop-releases\<version> with root executable "OrbitDesk Pool.exe",
  snapshots .t3\pool\userdata\statev2.sqlite before switching versions, disables
  upstream auto-update (T3CODE_DISABLE_AUTO_UPDATE=true), and launches the app
  using the exact .t3\pool paths and environment from orbitdesk\start-pool.ps1.

.PARAMETER Offline
  Skip GitHub API checks and launch the active/latest cached local release.

.PARAMETER Rollback
  Explicitly switch the next launch to the previous cached verified release and
  pin it until --latest or another --rollback. Never restores database snapshots.

.PARAMETER Latest
  Clear any rollback/version pin and update to the latest GitHub prerelease.

.PARAMETER Version
  Select a specific release version (with or without the "orbitdesk-" prefix)
  and pin it. Uses local cache when combined with -Offline.

.PARAMETER Check
  Check GitHub and local cache status without downloading, snapshotting, or
  launching.

.PARAMETER DownloadOnly
  Download, verify, and extract the target release without launching it.

.PARAMETER RepoRoot
  Optional repository root override (defaults to parent of scripts\).

.PARAMETER Help
  Show usage and documented limitations.

.NOTES
  Limitations:
  1. Windows x64 build only: targets OrbitDesk-Pool-win-x64.zip (ARM64 Windows
     runs under x64 emulation if enabled; 32-bit x86 is unsupported).
  2. GitHub API rate limits & pagination: unauthenticated api.github.com calls
     are limited to 60 requests/hour per IP and scan at most 10 pages (1000
     releases). Rate-limited or offline runs fall back to any cached release.
     Set ORBITDESK_GITHUB_TOKEN if higher API limits are needed.
  3. Asset-based "successful prerelease" check: GitHub Releases API does not
     expose workflow run status directly, so a release qualifies only when
     draft=false, prerelease=true, tag starts with "orbitdesk-", and both
     OrbitDesk-Pool-win-x64.zip and SHA256SUMS exist with size > 0 and uploaded
     state.
  4. Checksum trust model: verifies zip SHA-256 against SHA256SUMS fetched over
     HTTPS from the same GitHub release; does not verify Authenticode or GPG/
     Sigstore signatures.
  5. No unattended data restores or schema downgrades: SQLite snapshots are
     saved under .t3\pool-updates\snapshots (retaining newest 3) before version
     changes using node:sqlite online backup, but rollback switches only the
     binary. Older builds may not read newer schemas; restores remain manual.
  6. Upstream auto-update is disabled (T3CODE_DISABLE_AUTO_UPDATE=true) so
     upstream Electron feeds cannot overwrite OrbitDesk Pool.
  7. Lock & instance guard scope: .t3\desktop-releases\orbitdesk.lock prevents
     concurrent updater runs, and .t3\pool\userdata ownership/process probes
     block double-starting over an active local pool. Remote/WSL or separate
     T3CODE_HOME instances are outside this guard.
  8. Cache retention: retains up to 3 most recent complete versions under
     .t3\desktop-releases\ for rollback; older unused versions are pruned.
#>
param(
  [switch]$Offline,
  [switch]$Rollback,
  [switch]$Latest,
  [string]$Version,
  [switch]$Check,
  [switch]$DownloadOnly,
  [switch]$Help,
  [string]$RepoRoot,
  [Parameter(ValueFromRemainingArguments = $true)]
  [string[]]$ExtraArgs
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.IO.Compression.FileSystem

$DefaultRepo = "Axiom3D-YT/orbitdesk-pool"
$ArchiveAssetName = "OrbitDesk-Pool-win-x64.zip"
$ChecksumsAssetName = "SHA256SUMS"
$RootExeName = "OrbitDesk Pool.exe"
$TagPrefix = "orbitdesk-"
$CompleteMarkerName = ".orbitdesk-complete"
$MaxCachedVersions = 3

function Show-Usage {
  Write-Host @"
OrbitDesk Pool Launcher & Updater

Usage:
  orbitdesk\start-orbitdesk.bat [options]
  powershell -NoProfile -ExecutionPolicy Bypass -File orbitdesk\orbitdesk.ps1 [options]

Options:
  --check           Check latest GitHub release and local cache without downloading/launching
  --offline         Skip GitHub API and launch the active cached local version
  --rollback        Switch next launch to the previous verified cached version (no DB restore)
  --latest          Clear rollback/version pin and update to the latest prerelease
  --version <ver>   Install/launch a specific orbitdesk-<ver> release and pin it
  --download-only   Download, verify, and extract without launching
  --help, -h        Show this help and documented limitations

Limitations:
  - Targets Windows x64 archive ($ArchiveAssetName); no Authenticode/GPG signature check beyond SHA256SUMS.
  - GitHub unauthenticated API allows 60 req/hr per IP (falls back to cached build if offline/rate-limited).
  - "Successful prerelease" requires draft=false, prerelease=true, tag prefix '$TagPrefix', and uploaded $ArchiveAssetName + $ChecksumsAssetName.
  - Sets T3CODE_DISABLE_AUTO_UPDATE=true to prevent upstream Electron auto-updates.
  - Rollback changes the executable only (never auto-restores statev2.sqlite); older builds may reject newer DB schemas.
  - Refuses concurrent launcher runs and refuses to double-start over an active pool/OrbitDesk instance using .t3\pool.
"@
}

# Parse CLI-style arguments passed through start-orbitdesk.bat %*
if ($ExtraArgs) {
  for ($i = 0; $i -lt $ExtraArgs.Count; $i++) {
    $arg = $ExtraArgs[$i]
    switch -Regex ($arg) {
      '^(-h|--help|/\?)$' { $Help = $true; continue }
      '^--offline$' { $Offline = $true; continue }
      '^--rollback$' { $Rollback = $true; continue }
      '^--latest$' { $Latest = $true; continue }
      '^--check$' { $Check = $true; continue }
      '^--download-only$' { $DownloadOnly = $true; continue }
      '^--version=(.+)$' { $Version = $Matches[1]; continue }
      '^--version$' {
        if ($i + 1 -ge $ExtraArgs.Count) { throw "Missing value for --version." }
        $i++
        $Version = $ExtraArgs[$i]
        continue
      }
      default {
        Show-Usage
        throw "Unknown argument: $arg"
      }
    }
  }
}

if ($Help) {
  Show-Usage
  exit 0
}

if ($Rollback -and ($Latest -or $Version -or $Check -or $DownloadOnly -or $Offline)) {
  throw "--rollback cannot be combined with other action flags."
}
if ($Latest -and $Version) {
  throw "--latest and --version cannot be used together."
}
if ($Offline -and $Latest) {
  throw "--offline and --latest cannot be used together."
}

$rawArch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
if ($rawArch -eq "ARM64") {
  Write-Warning "Detected ARM64 Windows; $ArchiveAssetName is an x64 build and relies on x64 emulation."
} elseif ($rawArch -ne "AMD64") {
  throw "Unsupported Windows architecture '$rawArch'. $ArchiveAssetName requires x64 Windows."
}

if (-not $RepoRoot) {
  $RepoRoot = Split-Path -Parent $PSScriptRoot
}
$RepoRoot = [System.IO.Path]::GetFullPath($RepoRoot)

$T3Dir = Join-Path $RepoRoot ".t3"
$UpdatesDir = Join-Path $T3Dir "pool-updates"
$LastLaunchFile = Join-Path $UpdatesDir "last-launch.txt"
$SnapshotsDir = Join-Path $UpdatesDir "snapshots"
$HomeDir = Join-Path $T3Dir "pool"
$UserDataDir = Join-Path $HomeDir "userdata"
$DesktopUserDataDir = Join-Path $HomeDir "desktop-userdata"
$BundleDest = Join-Path $UserDataDir "pool-hub-bundle.json"
$Database = Join-Path $UserDataDir "statev2.sqlite"
$ReleasesRoot = Join-Path $T3Dir "desktop-releases"
$StateFile = Join-Path $ReleasesRoot "releases.json"
$LockFile = Join-Path $ReleasesRoot "orbitdesk.lock"
$Log = Join-Path $T3Dir "orbitdesk-last.log"

$Utf8NoBom = New-Object System.Text.UTF8Encoding $false

function Normalize-Version([string]$Raw) {
  if ([string]::IsNullOrWhiteSpace($Raw)) { return $null }
  $trimmed = $Raw.Trim()
  if ($trimmed.StartsWith($TagPrefix, [System.StringComparison]::Ordinal)) {
    $trimmed = $trimmed.Substring($TagPrefix.Length)
  }
  if ($trimmed -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$' -or $trimmed.Contains('..')) {
    return $null
  }
  return $trimmed
}

if ($Version) {
  $normalized = Normalize-Version $Version
  if (-not $normalized) {
    throw "Invalid version '$Version'. Expected safe characters matching ^[A-Za-z0-9][A-Za-z0-9._-]*$ without '..'."
  }
  $Version = $normalized
}

function Read-Utf8Text([string]$Path) {
  return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-Utf8TextAtomic([string]$Path, [string]$Content) {
  $parent = Split-Path -Parent $Path
  if (-not (Test-Path -LiteralPath $parent)) {
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
  }
  $tmp = "$Path.tmp.$PID." + [System.IO.Path]::GetRandomFileName()
  try {
    [System.IO.File]::WriteAllText($tmp, $Content, $Utf8NoBom)
    if (Test-Path -LiteralPath $Path) {
      Remove-Item -LiteralPath $Path -Force
    }
    Move-Item -LiteralPath $tmp -Destination $Path
  } finally {
    if (Test-Path -LiteralPath $tmp) {
      Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
  }
}

function Get-InstalledVersionDir([string]$Ver) {
  $safe = Normalize-Version $Ver
  if (-not $safe) { return $null }
  $candidate = Join-Path $ReleasesRoot $safe
  $fullRoot = [System.IO.Path]::GetFullPath($ReleasesRoot).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
  $fullCandidate = [System.IO.Path]::GetFullPath($candidate)
  if (-not $fullCandidate.StartsWith($fullRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
    return $null
  }
  return $fullCandidate
}

function Test-InstalledVersion([string]$Ver) {
  $dir = Get-InstalledVersionDir $Ver
  if (-not $dir -or -not (Test-Path -LiteralPath $dir -PathType Container)) { return $false }
  $exe = Join-Path $dir $RootExeName
  $marker = Join-Path $dir $CompleteMarkerName
  if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { return $false }
  if (-not (Test-Path -LiteralPath $marker -PathType Leaf)) { return $false }
  try {
    $meta = (Read-Utf8Text $marker) | ConvertFrom-Json
    return ($meta.version -eq $Ver)
  } catch {
    return $false
  }
}

function Read-ReleaseState {
  $defaultState = [PSCustomObject]@{
    pinnedVersion = $null
    skippedVersion = $null
    versions = @()
  }
  if (-not (Test-Path -LiteralPath $StateFile -PathType Leaf)) {
    return $defaultState
  }
  try {
    $raw = (Read-Utf8Text $StateFile) | ConvertFrom-Json
    $list = @()
    if ($null -ne $raw.PSObject.Properties['versions'] -and $null -ne $raw.versions) {
      foreach ($entry in @($raw.versions)) {
        if ($entry -and (Normalize-Version $entry.version)) {
          $list += [PSCustomObject]@{
            version = [string]$entry.version
            tag = if ($entry.tag) { [string]$entry.tag } else { "$TagPrefix$($entry.version)" }
            sha256 = if ($entry.sha256) { [string]$entry.sha256 } else { "" }
            publishedAt = if ($entry.publishedAt) { [string]$entry.publishedAt } else { "" }
            installedAt = if ($entry.installedAt) { [string]$entry.installedAt } else { "" }
          }
        }
      }
    }
    $pin = if ($null -ne $raw.PSObject.Properties['pinnedVersion'] -and $raw.pinnedVersion) { Normalize-Version ([string]$raw.pinnedVersion) } else { $null }
    $skip = if ($null -ne $raw.PSObject.Properties['skippedVersion'] -and $raw.skippedVersion) { Normalize-Version ([string]$raw.skippedVersion) } else { $null }
    return [PSCustomObject]@{
      pinnedVersion = $pin
      skippedVersion = $skip
      versions = @($list)
    }
  } catch {
    Write-Warning "Could not parse $StateFile; rebuilding state from cached releases."
    return $defaultState
  }
}

function Save-ReleaseState($State) {
  # Construct JSON manually for array safety under Windows PowerShell 5.1 ConvertTo-Json.
  $versionArrayJson = @()
  foreach ($v in @($State.versions)) {
    $versionArrayJson += (ConvertTo-Json -InputObject $v -Depth 4 -Compress)
  }
  $pinJson = if ($State.pinnedVersion) { ConvertTo-Json -InputObject ([string]$State.pinnedVersion) -Compress } else { "null" }
  $skipJson = if ($State.skippedVersion) { ConvertTo-Json -InputObject ([string]$State.skippedVersion) -Compress } else { "null" }
  $json = "{`r`n  `"pinnedVersion`": $pinJson,`r`n  `"skippedVersion`": $skipJson,`r`n  `"versions`": [`r`n"
  if ($versionArrayJson.Count -gt 0) {
    $json += "    " + ($versionArrayJson -join ",`r`n    ") + "`r`n"
  }
  $json += "  ]`r`n}`r`n"
  Write-Utf8TextAtomic -Path $StateFile -Content $json
}

function Record-InstalledVersion($State, $Record) {
  $remaining = @($State.versions | Where-Object { $_.version -ne $Record.version })
  $State.versions = @($Record) + @($remaining)
  return $State
}

function Find-FallbackCachedVersion($State) {
  foreach ($entry in @($State.versions)) {
    if (Test-InstalledVersion $entry.version) {
      return $entry
    }
  }
  if (Test-Path -LiteralPath $ReleasesRoot -PathType Container) {
    $dirs = Get-ChildItem -LiteralPath $ReleasesRoot -Directory -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -notlike '.*' } |
      Sort-Object LastWriteTimeUtc -Descending
    foreach ($dir in $dirs) {
      if (Test-InstalledVersion $dir.Name) {
        return [PSCustomObject]@{
          version = $dir.Name
          tag = "$TagPrefix$($dir.Name)"
          sha256 = ""
          publishedAt = ""
          installedAt = $dir.LastWriteTimeUtc.ToString("o")
        }
      }
    }
  }
  return $null
}

function Get-HttpStatusCode($Exception) {
  try {
    if ($Exception -and $Exception.Response -and $Exception.Response.StatusCode) {
      return [int]$Exception.Response.StatusCode
    }
  } catch {}
  return 0
}

function Invoke-WithRetry([scriptblock]$Action, [int]$MaxAttempts = 3) {
  for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
    try {
      return & $Action
    } catch {
      $status = Get-HttpStatusCode $_.Exception
      $retryable = ($status -eq 0 -or $status -eq 408 -or $status -ge 500)
      if (-not $retryable -or $attempt -ge $MaxAttempts) {
        throw
      }
      Start-Sleep -Seconds $attempt
    }
  }
}

function Get-GitHubHeaders {
  $headers = @{
    "User-Agent" = "orbitdesk-pool-launcher"
    "Accept" = "application/vnd.github+json"
    "X-GitHub-Api-Version" = "2022-11-28"
  }
  if (-not [string]::IsNullOrWhiteSpace($env:ORBITDESK_GITHUB_TOKEN)) {
    $headers["Authorization"] = "Bearer $($env:ORBITDESK_GITHUB_TOKEN.Trim())"
  }
  return $headers
}

function Test-ReleaseAssetReady($Asset, [string]$ExpectedOriginScheme) {
  if (-not $Asset) { return $false }
  if ([long]$Asset.size -le 0) { return $false }
  if ($null -ne $Asset.PSObject.Properties['state'] -and $Asset.state) {
    if ([string]$Asset.state -ne "uploaded") { return $false }
  }
  $url = [string]$Asset.browser_download_url
  if ([string]::IsNullOrWhiteSpace($url)) { return $false }
  if ($ExpectedOriginScheme -eq "https") {
    return $url.StartsWith("https://", [System.StringComparison]::OrdinalIgnoreCase)
  }
  return ($url.StartsWith("https://", [System.StringComparison]::OrdinalIgnoreCase) -or
    $url.StartsWith("http://127.0.0.1:", [System.StringComparison]::OrdinalIgnoreCase) -or
    $url.StartsWith("http://localhost:", [System.StringComparison]::OrdinalIgnoreCase))
}

function Resolve-GitHubRelease([string]$TargetVersion) {
  $apiBase = if ($env:ORBITDESK_API_BASE_URL) { $env:ORBITDESK_API_BASE_URL.TrimEnd('/') } else { "https://api.github.com" }
  $repo = if ($env:ORBITDESK_REPO) { $env:ORBITDESK_REPO.Trim() } else { $DefaultRepo }
  $scheme = if ($apiBase.StartsWith("https://", [System.StringComparison]::OrdinalIgnoreCase)) { "https" } else { "http" }
  $headers = Get-GitHubHeaders
  $candidates = @()

  for ($page = 1; $page -le 10; $page++) {
    $uri = "$apiBase/repos/$repo/releases?per_page=100&page=$page"
    $pageItems = Invoke-WithRetry {
      Invoke-RestMethod -Uri $uri -Headers $headers -TimeoutSec 20
    }
    $items = @($pageItems)
    if ($items.Count -eq 0) { break }

    foreach ($rel in $items) {
      if (-not $rel) { continue }
      if ($rel.draft -eq $true) { continue }
      if ($rel.prerelease -ne $true) { continue }
      $tag = [string]$rel.tag_name
      if (-not $tag.StartsWith($TagPrefix, [System.StringComparison]::Ordinal)) { continue }
      $ver = Normalize-Version $tag
      if (-not $ver) { continue }
      if ($TargetVersion -and $ver -ne $TargetVersion) { continue }

      $assets = @($rel.assets)
      $zipAsset = $assets | Where-Object { $_.name -eq $ArchiveAssetName } | Select-Object -First 1
      $sumsAsset = $assets | Where-Object { $_.name -eq $ChecksumsAssetName } | Select-Object -First 1
      if (-not (Test-ReleaseAssetReady $zipAsset $scheme)) { continue }
      if (-not (Test-ReleaseAssetReady $sumsAsset $scheme)) { continue }

      $tsRaw = if ($rel.published_at) { [string]$rel.published_at } else { [string]$rel.created_at }
      $ts = [datetimeoffset]::MinValue
      [void][datetimeoffset]::TryParse($tsRaw, [ref]$ts)

      $candidates += [PSCustomObject]@{
        version = $ver
        tag = $tag
        publishedAt = $tsRaw
        publishedSort = $ts
        zipUrl = [string]$zipAsset.browser_download_url
        zipSize = [long]$zipAsset.size
        sumsUrl = [string]$sumsAsset.browser_download_url
      }
    }

    if ($candidates.Count -gt 0) { break }
    if ($items.Count -lt 100) { break }
  }

  if ($candidates.Count -eq 0) { return $null }
  return ($candidates | Sort-Object publishedSort -Descending | Select-Object -First 1)
}

function Parse-ExpectedSha256([string]$SumsPath, [string]$ArchiveName) {
  $lines = [System.IO.File]::ReadAllLines($SumsPath, [System.Text.Encoding]::UTF8)
  $pattern = '^\s*([a-fA-F0-9]{64})\s+\*?(\./)?' + [regex]::Escape($ArchiveName) + '\s*$'
  $hashes = @()
  foreach ($line in $lines) {
    if ($line -match $pattern) {
      $hashes += $Matches[1].ToLowerInvariant()
    }
  }
  $unique = @($hashes | Select-Object -Unique)
  if ($unique.Count -eq 0) {
    throw "Verification failed: '$ArchiveName' is not listed in $ChecksumsAssetName."
  }
  if ($unique.Count -gt 1) {
    throw "Verification failed: conflicting SHA256 entries for '$ArchiveName' in $ChecksumsAssetName."
  }
  return $unique[0]
}

function Expand-ZipSafely([string]$ZipPath, [string]$DestinationDir) {
  New-Item -ItemType Directory -Force -Path $DestinationDir | Out-Null
  $destFull = [System.IO.Path]::GetFullPath($DestinationDir).TrimEnd('\', '/')
  $destPrefix = $destFull + [System.IO.Path]::DirectorySeparatorChar

  $archive = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
  try {
    if ($archive.Entries.Count -eq 0) {
      throw "Verification failed: archive is empty ($ZipPath)."
    }
    foreach ($entry in $archive.Entries) {
      $rawName = $entry.FullName
      if ([string]::IsNullOrWhiteSpace($rawName)) {
        throw (New-Object System.Security.SecurityException "Unsafe archive entry: empty path.")
      }
      if ($rawName.StartsWith('/') -or $rawName.StartsWith('\') -or $rawName -match '^[A-Za-z]:') {
        throw (New-Object System.Security.SecurityException "Unsafe archive entry path: $rawName")
      }
      $segments = $rawName -split '[\\/]'
      if ($segments -contains '..') {
        throw (New-Object System.Security.SecurityException "Unsafe archive traversal entry: $rawName")
      }
      # Reject POSIX symlink entries (S_IFLNK = 0xA000 in upper 16 bits of ExternalAttributes)
      $unixMode = ([int64]$entry.ExternalAttributes -shr 16) -band 0xF000
      if ($unixMode -eq 0xA000) {
        throw (New-Object System.Security.SecurityException "Unsafe symlink entry in archive: $rawName")
      }

      $relNative = ($rawName -replace '/', '\').TrimEnd('\')
      if (-not $relNative) { continue }
      $targetFull = [System.IO.Path]::GetFullPath((Join-Path $destFull $relNative))
      if (-not $targetFull.StartsWith($destPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw (New-Object System.Security.SecurityException "Unsafe archive extraction target outside destination: $rawName")
      }

      if ($rawName.EndsWith('/') -or $rawName.EndsWith('\')) {
        New-Item -ItemType Directory -Force -Path $targetFull | Out-Null
      } else {
        $parent = Split-Path -Parent $targetFull
        if (-not (Test-Path -LiteralPath $parent)) {
          New-Item -ItemType Directory -Force -Path $parent | Out-Null
        }
        $inStream = $entry.Open()
        try {
          $outStream = [System.IO.File]::Open($targetFull, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
          try {
            $inStream.CopyTo($outStream)
          } finally {
            $outStream.Dispose()
          }
        } finally {
          $inStream.Dispose()
        }
      }
    }
  } finally {
    $archive.Dispose()
  }
}

function Cleanup-StaleStagingDirs {
  if (-not (Test-Path -LiteralPath $ReleasesRoot -PathType Container)) { return }
  Get-ChildItem -LiteralPath $ReleasesRoot -Directory -Filter ".staging-*" -ErrorAction SilentlyContinue | ForEach-Object {
    Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
  }
}

function Install-OrbitDeskRelease($Release) {
  $ver = $Release.version
  $targetDir = Get-InstalledVersionDir $ver
  if (-not $targetDir) {
    throw "Refusing unsafe release directory for version '$ver'."
  }
  if (Test-InstalledVersion $ver) {
    Write-Host "OrbitDesk Pool $ver is already cached and verified."
    return [PSCustomObject]@{
      version = $ver
      tag = $Release.tag
      sha256 = ""
      publishedAt = $Release.publishedAt
      installedAt = (Get-Date).ToUniversalTime().ToString("o")
    }
  }

  Cleanup-StaleStagingDirs
  $staging = Join-Path $ReleasesRoot (".staging-" + $ver + "-" + $PID + "-" + [System.IO.Path]::GetRandomFileName())
  New-Item -ItemType Directory -Force -Path $staging | Out-Null
  $savedProgress = $ProgressPreference
  try {
    $ProgressPreference = "SilentlyContinue"
    $sumsPath = Join-Path $staging $ChecksumsAssetName
    $zipPath = Join-Path $staging $ArchiveAssetName
    $headers = Get-GitHubHeaders

    Write-Host "Downloading $ChecksumsAssetName for $($Release.tag)..."
    Invoke-WithRetry {
      Invoke-WebRequest -Uri $Release.sumsUrl -OutFile $sumsPath -Headers $headers -UseBasicParsing -TimeoutSec 30
    }
    $expectedSha = Parse-ExpectedSha256 -SumsPath $sumsPath -ArchiveName $ArchiveAssetName

    $sizeMb = [Math]::Round($Release.zipSize / 1MB, 1)
    Write-Host "Downloading $ArchiveAssetName ($sizeMb MB)..."
    Invoke-WithRetry {
      Invoke-WebRequest -Uri $Release.zipUrl -OutFile $zipPath -Headers $headers -UseBasicParsing -TimeoutSec 300
    }

    Write-Host "Verifying $ArchiveAssetName against $ChecksumsAssetName..."
    $actualSha = (Get-FileHash -Algorithm SHA256 -LiteralPath $zipPath).Hash.ToLowerInvariant()
    if ($actualSha -ne $expectedSha) {
      # Distinguish checksum verification failure from network errors so caller never silently ignores tampering.
      $err = New-Object System.Security.SecurityException "SHA-256 verification failed for $ArchiveAssetName (expected $expectedSha, got $actualSha)."
      throw $err
    }

    Write-Host "Extracting safely to .t3\desktop-releases\$ver..."
    $unpackDir = Join-Path $staging "unpacked"
    Expand-ZipSafely -ZipPath $zipPath -DestinationDir $unpackDir

    $payloadDir = $null
    if (Test-Path -LiteralPath (Join-Path $unpackDir $RootExeName) -PathType Leaf) {
      $payloadDir = $unpackDir
    } else {
      $topFiles = @(Get-ChildItem -LiteralPath $unpackDir -File -ErrorAction SilentlyContinue)
      $topDirs = @(Get-ChildItem -LiteralPath $unpackDir -Directory -ErrorAction SilentlyContinue)
      if ($topFiles.Count -eq 0 -and $topDirs.Count -eq 1) {
        $nestedExe = Join-Path $topDirs[0].FullName $RootExeName
        if (Test-Path -LiteralPath $nestedExe -PathType Leaf) {
          $payloadDir = $topDirs[0].FullName
        }
      }
    }
    if (-not $payloadDir) {
      throw "Verification failed: extracted archive does not contain root executable '$RootExeName'."
    }

    $installedAt = (Get-Date).ToUniversalTime().ToString("o")
    $markerObj = [PSCustomObject]@{
      version = $ver
      tag = $Release.tag
      sha256 = $actualSha
      installedAt = $installedAt
    }
    Write-Utf8TextAtomic -Path (Join-Path $payloadDir $CompleteMarkerName) -Content (ConvertTo-Json -InputObject $markerObj -Depth 3)

    if (Test-Path -LiteralPath $targetDir) {
      Remove-Item -LiteralPath $targetDir -Recurse -Force
    }
    Move-Item -LiteralPath $payloadDir -Destination $targetDir

    return [PSCustomObject]@{
      version = $ver
      tag = $Release.tag
      sha256 = $actualSha
      publishedAt = $Release.publishedAt
      installedAt = $installedAt
    }
  } finally {
    $ProgressPreference = $savedProgress
    if (Test-Path -LiteralPath $staging) {
      Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
    }
  }
}

function Find-RunningPoolInstance {
  $nodeCmd = Get-Command node -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  $ownerSqlite = Join-Path $UserDataDir "server-owner.sqlite"
  $ownerProbeOk = $false

  if ($nodeCmd -and (Test-Path -LiteralPath $ownerSqlite -PathType Leaf)) {
    $probeScript = "import {DatabaseSync} from 'node:sqlite'; try { const db=new DatabaseSync(process.argv[1],{readOnly:true}); try { db.exec('PRAGMA busy_timeout = 0'); db.prepare('SELECT count(*) FROM sqlite_master').get(); process.exit(0); } finally { db.close(); } } catch (e) { if (e && e.errcode === 5) process.exit(2); process.exit(3); }"
    $prevEap = $ErrorActionPreference
    try {
      $ErrorActionPreference = "Continue"
      & $nodeCmd.Source --input-type=module -e $probeScript $ownerSqlite 2>$null
      if ($LASTEXITCODE -eq 2) {
        return "server-owner.sqlite lock is currently held by a running backend"
      }
      if ($LASTEXITCODE -eq 0) {
        $ownerProbeOk = $true
      }
    } catch {} finally {
      $ErrorActionPreference = $prevEap
    }
  }

  $chromiumLock = Join-Path $DesktopUserDataDir "lockfile"
  if (Test-Path -LiteralPath $chromiumLock -PathType Leaf) {
    try {
      $fs = [System.IO.File]::Open($chromiumLock, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
      $fs.Dispose()
    } catch [System.IO.IOException] {
      return "desktop-userdata Chromium lockfile is held by a running desktop instance"
    }
  }

  $cimProcs = $null
  try {
    $cimProcs = @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop)
  } catch {
    $cimProcs = $null
  }

  $runtimeJson = Join-Path $UserDataDir "server-runtime.json"
  if (Test-Path -LiteralPath $runtimeJson -PathType Leaf) {
    try {
      $rt = (Read-Utf8Text $runtimeJson) | ConvertFrom-Json
      $rtPid = 0
      if ($rt -and [int]::TryParse([string]$rt.pid, [ref]$rtPid) -and $rtPid -gt 0) {
        $alive = Get-Process -Id $rtPid -ErrorAction SilentlyContinue
        if ($alive) {
          $procName = [string]$alive.ProcessName
          $looksLikeT3 = ($procName -match '^(node|electron|OrbitDesk Pool|T3 Code)')
          $portActive = $false
          $rtPort = 0
          if ([int]::TryParse([string]$rt.port, [ref]$rtPort) -and $rtPort -gt 0) {
            try {
              $tcp = New-Object System.Net.Sockets.TcpClient
              try {
                $iar = $tcp.BeginConnect([System.Net.IPAddress]::Loopback, $rtPort, $null, $null)
                if ($iar.AsyncWaitHandle.WaitOne(150, $false) -and $tcp.Connected) {
                  $portActive = $true
                }
              } finally {
                $tcp.Dispose()
              }
            } catch {}
          }
          if ((-not $ownerProbeOk -and $looksLikeT3) -or $portActive) {
            return "server-runtime.json references live PID $rtPid ($procName, port $rtPort)"
          }
        }
      }
    } catch {}
  }

  if ($cimProcs) {
    $releasesPrefix = [System.IO.Path]::GetFullPath($ReleasesRoot).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    $desktopUserDataFull = [System.IO.Path]::GetFullPath($DesktopUserDataDir).TrimEnd('\', '/')
    $homeFull = [System.IO.Path]::GetFullPath($HomeDir).TrimEnd('\', '/')

    foreach ($p in $cimProcs) {
      if ([int]$p.ProcessId -eq $PID) { continue }
      $exePath = [string]$p.ExecutablePath
      $cmdLine = [string]$p.CommandLine
      if ($exePath -and $exePath.StartsWith($releasesPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        return "process PID $($p.ProcessId) running from $exePath"
      }
      if ($cmdLine -and ($cmdLine.IndexOf($desktopUserDataFull, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)) {
        return "process PID $($p.ProcessId) ($($p.Name)) using $desktopUserDataFull"
      }
      if ($cmdLine -and
          ($cmdLine.IndexOf($homeFull, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -and
          ($p.Name -match '^(electron|node|OrbitDesk Pool|T3 Code)' -or $cmdLine -match 'start-electron|main\.cjs|apps[\\/]server')) {
        return "process PID $($p.ProcessId) ($($p.Name)) using $homeFull"
      }
      if ($cmdLine -and ($cmdLine -match '(?:orbitdesk|scripts)[\\/]start-pool\.ps1|apps[\\/]desktop[\\/]scripts[\\/]start-electron\.mjs|apps[\\/]desktop[\\/]dist-electron[\\/]main\.cjs')) {
        $repoName = Split-Path -Leaf $RepoRoot
        if (($cmdLine.IndexOf($RepoRoot, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or ($cmdLine -match 't3-pool-\d{13}') -or ($repoName -and $cmdLine.IndexOf($repoName, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)) {
          return "old pool launcher/desktop process PID $($p.ProcessId) ($($p.Name))"
        }
      }
    }
  } else {
    $releasesPrefix = [System.IO.Path]::GetFullPath($ReleasesRoot).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) {
      if ($p.Id -eq $PID) { continue }
      try {
        if ($p.Path -and $p.Path.StartsWith($releasesPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
          return "process PID $($p.Id) running from $($p.Path)"
        }
      } catch {}
    }
  }

  return $null
}

function Invoke-DatabaseSnapshot([string]$TargetVersion, [string]$FallbackNodeExe) {
  $launchId = "$TagPrefix$TargetVersion"
  $lastLaunchValue = ""
  if (Test-Path -LiteralPath $LastLaunchFile -PathType Leaf) {
    $lastLaunchValue = ([string](Get-Content -LiteralPath $LastLaunchFile -Raw)).Trim()
  }
  if ($lastLaunchValue -eq $launchId) {
    return
  }

  if (-not (Test-Path -LiteralPath $UpdatesDir)) {
    New-Item -ItemType Directory -Force -Path $UpdatesDir | Out-Null
  }

  if (Test-Path -LiteralPath $Database -PathType Leaf) {
    $snapshots = New-Item -ItemType Directory -Force -Path $SnapshotsDir
    $snapshot = Join-Path $snapshots.FullName ("before-" + $launchId + "-" + (Get-Date -Format "yyyyMMdd-HHmmss-fff") + ".sqlite")
    $backupScript = "import {DatabaseSync,backup} from 'node:sqlite'; const db=new DatabaseSync(process.argv[1],{readOnly:true}); try { await backup(db,process.argv[2]) } finally { db.close() }"

    $nodeCmd = Get-Command node -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $ran = $false
    $prevEap = $ErrorActionPreference
    try {
      $ErrorActionPreference = "Continue"
      if ($nodeCmd) {
        & $nodeCmd.Source --input-type=module -e $backupScript $Database "$snapshot.tmp"
        $ran = $true
      } elseif ($FallbackNodeExe -and (Test-Path -LiteralPath $FallbackNodeExe -PathType Leaf)) {
        $prevRunAsNode = $env:ELECTRON_RUN_AS_NODE
        try {
          $env:ELECTRON_RUN_AS_NODE = "1"
          & $FallbackNodeExe --input-type=module -e $backupScript $Database "$snapshot.tmp"
          $ran = $true
        } finally {
          if ($null -eq $prevRunAsNode) {
            Remove-Item Env:ELECTRON_RUN_AS_NODE -ErrorAction SilentlyContinue
          } else {
            $env:ELECTRON_RUN_AS_NODE = $prevRunAsNode
          }
        }
      }
    } finally {
      $ErrorActionPreference = $prevEap
    }

    if (-not $ran -or $LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath "$snapshot.tmp" -PathType Leaf)) {
      if (Test-Path -LiteralPath "$snapshot.tmp") {
        Remove-Item -LiteralPath "$snapshot.tmp" -Force -ErrorAction SilentlyContinue
      }
      throw "Database snapshot failed. Launch cancelled."
    }

    Move-Item -LiteralPath "$snapshot.tmp" -Destination $snapshot
    Write-Host "Database backup saved to $snapshot"
    Get-ChildItem -LiteralPath $snapshots.FullName -Filter 'before-*.sqlite' -File |
      Sort-Object LastWriteTime -Descending | Select-Object -Skip 3 | Remove-Item -ErrorAction Continue
  }

  Set-Content -LiteralPath $LastLaunchFile -Value $launchId -Encoding ascii
}

function Prune-OldCachedReleases($State) {
  $keep = @{}
  foreach ($entry in ($State.versions | Select-Object -First $MaxCachedVersions)) {
    if ($entry -and $entry.version) { $keep[$entry.version] = $true }
  }
  if ($State.pinnedVersion) { $keep[$State.pinnedVersion] = $true }

  if (-not (Test-Path -LiteralPath $ReleasesRoot -PathType Container)) { return }
  foreach ($dir in (Get-ChildItem -LiteralPath $ReleasesRoot -Directory -ErrorAction SilentlyContinue)) {
    if ($dir.Name -like '.*') { continue }
    if ($keep.ContainsKey($dir.Name)) { continue }
    try {
      Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction Stop
    } catch {
      Write-Warning "Retained cached release directory $($dir.FullName): $($_.Exception.Message)"
    }
  }
}

function Get-AvailablePoolPort {
  $port = 13873
  while ($port -lt 13973) {
    $listener = $null
    try {
      $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $port)
      $listener.Start()
      $listener.Stop()
      return $port
    } catch {
      if ($listener) {
        try { $listener.Stop() } catch {}
      }
      $port++
    }
  }
  throw "No available pool port."
}

New-Item -ItemType Directory -Force -Path $T3Dir | Out-Null
New-Item -ItemType Directory -Force -Path $ReleasesRoot | Out-Null

$transcriptStarted = $false
$lockStream = $null

try {
  try {
    Start-Transcript -Path $Log -Force | Out-Null
    $transcriptStarted = $true
  } catch {
    Write-Warning "Could not start transcript at $Log : $($_.Exception.Message)"
  }

  try {
    $lockStream = [System.IO.File]::Open($LockFile, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    $lockBytes = $Utf8NoBom.GetBytes("pid=$PID`r`nstarted=$((Get-Date).ToString('o'))`r`n")
    $lockStream.SetLength(0)
    $lockStream.Write($lockBytes, 0, $lockBytes.Length)
    $lockStream.Flush()
  } catch [System.IO.IOException] {
    throw "Another OrbitDesk Pool launcher/updater run is already in progress ($LockFile). Wait for it to finish and retry."
  }

  $state = Read-ReleaseState

  if ($Rollback) {
    if ($state.versions.Count -lt 2) {
      throw "No earlier verified OrbitDesk Pool build available for rollback. No changes made."
    }
    $current = $state.versions[0]
    $previous = $state.versions[1]
    if (-not (Test-InstalledVersion $previous.version)) {
      throw "Previous release '$($previous.version)' is missing or incomplete under $ReleasesRoot. No changes made."
    }

    $rest = @()
    if ($state.versions.Count -gt 2) {
      $rest = @($state.versions | Select-Object -Skip 2)
    }
    $state.versions = @($previous, $current) + $rest
    if ($state.pinnedVersion -eq $previous.version) {
      $state.pinnedVersion = $null
      $state.skippedVersion = $null
    } else {
      $state.pinnedVersion = $previous.version
      $state.skippedVersion = $current.version
    }
    Save-ReleaseState $state

    Write-Host "Next launch will use OrbitDesk Pool $($previous.version) (previous: $($current.version))."
    Write-Host "User data and statev2.sqlite were NOT modified (no automatic data restore)."
    Write-Host "Snapshots remain under $SnapshotsDir. Run --rollback again to switch back, or --latest to resume updates."
    $runningNote = Find-RunningPoolInstance
    if ($runningNote) {
      Write-Host "Note: an instance is currently running ($runningNote). Restart it for the rollback to take effect."
    }
    exit 0
  }

  if ($Latest) {
    $state.pinnedVersion = $null
    $state.skippedVersion = $null
  }

  $selectedRecord = $null
  $remoteRelease = $null

  if ($Offline) {
    if ($Version) {
      if (-not (Test-InstalledVersion $Version)) {
        throw "Offline mode: requested version '$Version' is not installed under $ReleasesRoot."
      }
      $existing = $state.versions | Where-Object { $_.version -eq $Version } | Select-Object -First 1
      $selectedRecord = if ($existing) { $existing } else {
        [PSCustomObject]@{ version = $Version; tag = "$TagPrefix$Version"; sha256 = ""; publishedAt = ""; installedAt = "" }
      }
    } else {
      $selectedRecord = Find-FallbackCachedVersion $state
      if (-not $selectedRecord) {
        throw "Offline mode: no verified OrbitDesk Pool release found in $ReleasesRoot."
      }
    }
    Write-Host "Offline mode: using cached OrbitDesk Pool $($selectedRecord.version)."
  } elseif ($state.pinnedVersion -and -not $Version -and -not $Latest) {
    if (Test-InstalledVersion $state.pinnedVersion) {
      $existing = $state.versions | Where-Object { $_.version -eq $state.pinnedVersion } | Select-Object -First 1
      $selectedRecord = if ($existing) { $existing } else {
        [PSCustomObject]@{ version = $state.pinnedVersion; tag = "$TagPrefix$($state.pinnedVersion)"; sha256 = ""; publishedAt = ""; installedAt = "" }
      }
      Write-Host "Using rollback-pinned OrbitDesk Pool $($selectedRecord.version) (skipping $($state.skippedVersion))."
      Write-Host "Run with --latest to resume automatic updates, or --rollback to switch back."
      if ($Check) {
        try {
          $peek = Resolve-GitHubRelease $null
          if ($peek -and $peek.version -ne $selectedRecord.version) {
            Write-Host "Latest GitHub prerelease available: $($peek.tag) (published $($peek.publishedAt))."
          }
        } catch {
          Write-Host "GitHub check unavailable while checking latest: $($_.Exception.Message)"
        }
      }
    } else {
      Write-Warning "Pinned version '$($state.pinnedVersion)' is missing; clearing pin and checking GitHub."
      $state.pinnedVersion = $null
      $state.skippedVersion = $null
    }
  }

  if (-not $selectedRecord) {
    try {
      Write-Host "Checking GitHub for OrbitDesk Pool prereleases..."
      $remoteRelease = Resolve-GitHubRelease $Version
      if (-not $remoteRelease) {
        if ($Version) {
          throw "No non-draft successful prerelease '$TagPrefix$Version' with $ArchiveAssetName and $ChecksumsAssetName was found on GitHub."
        }
        throw "No non-draft successful prerelease with prefix '$TagPrefix' and $ArchiveAssetName + $ChecksumsAssetName was found on GitHub."
      }
    } catch {
      $apiError = $_.Exception.Message
      if ($Version -and (Test-InstalledVersion $Version)) {
        Write-Warning "GitHub check failed ($apiError). Falling back to cached version $Version."
        $existing = $state.versions | Where-Object { $_.version -eq $Version } | Select-Object -First 1
        $selectedRecord = if ($existing) { $existing } else {
          [PSCustomObject]@{ version = $Version; tag = "$TagPrefix$Version"; sha256 = ""; publishedAt = ""; installedAt = "" }
        }
      } elseif (-not $Version) {
        $fallback = Find-FallbackCachedVersion $state
        if ($fallback) {
          Write-Warning "GitHub check failed ($apiError). Falling back to cached OrbitDesk Pool $($fallback.version)."
          $selectedRecord = $fallback
        } else {
          throw "GitHub check failed ($apiError) and no cached OrbitDesk Pool release exists in $ReleasesRoot."
        }
      } else {
        throw
      }
    }
  }

  if ($Check) {
    if ($remoteRelease) {
      $cached = Test-InstalledVersion $remoteRelease.version
      Write-Host "Latest qualifying prerelease: $($remoteRelease.tag) (published $($remoteRelease.publishedAt))"
      Write-Host "Local cache status: $(if ($cached) { 'installed and verified' } else { 'not yet downloaded' })"
    } elseif ($selectedRecord) {
      Write-Host "Selected local cached version: $($selectedRecord.version)"
    }
    $runningNote = Find-RunningPoolInstance
    Write-Host "Active pool instance: $(if ($runningNote) { $runningNote } else { 'none detected' })"
    exit 0
  }

  if ($remoteRelease) {
    try {
      $installedRecord = Install-OrbitDeskRelease $remoteRelease
      $selectedRecord = $installedRecord
      if ($Version) {
        $state.pinnedVersion = $installedRecord.version
        $state.skippedVersion = $null
      }
      $state = Record-InstalledVersion $state $installedRecord
      Save-ReleaseState $state
    } catch [System.Security.SecurityException] {
      throw
    } catch {
      if ($_.Exception.Message -like "Verification failed:*") {
        throw
      }
      if (Test-InstalledVersion $remoteRelease.version) {
        $selectedRecord = [PSCustomObject]@{
          version = $remoteRelease.version
          tag = $remoteRelease.tag
          sha256 = ""
          publishedAt = $remoteRelease.publishedAt
          installedAt = ""
        }
      } else {
        $fallback = if ($Version) { $null } else { Find-FallbackCachedVersion $state }
        if ($fallback) {
          Write-Warning "Download/install failed ($($_.Exception.Message)). Falling back to cached OrbitDesk Pool $($fallback.version)."
          $selectedRecord = $fallback
        } else {
          throw
        }
      }
    }
  } elseif ($selectedRecord) {
    if ($Version) {
      $state.pinnedVersion = $selectedRecord.version
      $state.skippedVersion = $null
    }
    $state = Record-InstalledVersion $state $selectedRecord
    Save-ReleaseState $state
  }

  $targetVersion = $selectedRecord.version
  $targetDir = Get-InstalledVersionDir $targetVersion
  $targetExe = Join-Path $targetDir $RootExeName
  if (-not (Test-InstalledVersion $targetVersion)) {
    throw "Installed version '$targetVersion' is missing or corrupt at $targetDir."
  }

  Prune-OldCachedReleases $state

  if ($DownloadOnly) {
    Write-Host "OrbitDesk Pool $targetVersion is ready at $targetExe"
    exit 0
  }

  $running = Find-RunningPoolInstance
  if ($running) {
    throw "An existing Pool / OrbitDesk Pool instance is already running against $HomeDir ($running). Close it first; refusing to double-start."
  }

  if (-not (Test-Path -LiteralPath $BundleDest)) {
    Write-Host "No pool-hub-bundle.json found in $UserDataDir."
    if (-not [Console]::IsInputRedirected) {
      $bundleSrc = Read-Host "Path to pool-hub-bundle.json to seed (or press Enter to skip)"
      if ($null -ne $bundleSrc) {
        $bundleSrc = $bundleSrc.Trim('"')
      }
      if ($bundleSrc) {
        if (-not (Test-Path -LiteralPath $bundleSrc)) {
          throw "Bundle file not found: $bundleSrc"
        }
        New-Item -ItemType Directory -Force -Path $UserDataDir | Out-Null
        Copy-Item -LiteralPath $bundleSrc -Destination $BundleDest -Force
        Write-Host "Copied bundle to $BundleDest"
      }
    }
  }

  Invoke-DatabaseSnapshot -TargetVersion $targetVersion -FallbackNodeExe $targetExe

  $port = Get-AvailablePoolPort

  $env:T3CODE_HOME = $HomeDir
  $env:T3CODE_USER_DATA_DIR = $DesktopUserDataDir
  $env:T3CODE_DESKTOP_APP_USER_MODEL_ID = "io.axiom3d.orbitdesk.pool"
  $env:T3CODE_PORT = "$port"
  $env:T3CODE_DISABLE_AUTO_UPDATE = "true"

  Write-Host "Starting OrbitDesk Pool $targetVersion on port $port (home: $env:T3CODE_HOME)..."
  $appOutLog = Join-Path $T3Dir "orbitdesk-app.log"
  $appErrLog = Join-Path $T3Dir "orbitdesk-app.err.log"
  $proc = Start-Process -FilePath $targetExe -WorkingDirectory $targetDir -RedirectStandardOutput $appOutLog -RedirectStandardError $appErrLog -PassThru
  if (-not $proc) {
    throw "Failed to launch $targetExe."
  }
  Write-Host "Launched OrbitDesk Pool PID $($proc.Id)."
} finally {
  if ($lockStream) {
    try { $lockStream.Dispose() } catch {}
  }
  if ($transcriptStarted) {
    try { Stop-Transcript | Out-Null } catch {}
  }
}
