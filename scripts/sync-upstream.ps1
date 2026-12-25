$ErrorActionPreference = "Continue"
$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

New-Item -ItemType Directory -Force ".t3" | Out-Null
$Log = Join-Path $RepoRoot ".t3\sync-last.log"

Start-Transcript -Path $Log -Force | Out-Null
try {
  Write-Host "=== Syncing pool-main onto latest pingdotgg/t3code:main ==="
  & pnpm run sync:upstream
  if ($LASTEXITCODE -ne 0) {
    Write-Host ""
    Write-Host "[!] Sync failed or paused on code conflicts. See $Log"
    Write-Host "    Resolve any listed files, run git add, then: pnpm run sync:upstream -- --continue"
    exit 1
  }

  Write-Host ""
  Write-Host "=== Pushing updated main and pool-main to origin ==="
  & git push --force-with-lease origin main pool-main
  if ($LASTEXITCODE -ne 0) {
    Write-Host ""
    Write-Host "[!] Push to origin failed. See $Log"
    exit 1
  }

  Write-Host ""
  Write-Host "=== Done! Log saved to $Log ==="
} finally {
  Stop-Transcript | Out-Null
}
