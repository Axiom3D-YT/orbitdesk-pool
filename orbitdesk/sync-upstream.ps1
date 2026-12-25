$ErrorActionPreference = "Stop"
Set-Location (Split-Path -Parent $PSScriptRoot)
$Logs = New-Item -ItemType Directory -Force ".t3\pool-updates\logs"
$Log = Join-Path $Logs.FullName ("sync-" + (Get-Date -Format "yyyyMMdd-HHmmss-fff") + "-$PID.log")
$ResumeUpdate = $args -contains '--continue'
$Dashboard = ![Console]::IsOutputRedirected -and (!$args.Count -or $args -contains '--continue')
Start-Transcript -Path $Log | Out-Null
try {
  if ($Dashboard) {
    . "$PSScriptRoot\pool-progress.ps1"
    $env:T3_POOL_PROGRESS = "1"
    Write-Host "T3 Pool   |   Full log: $Log" -ForegroundColor Cyan
  }
  $ErrorActionPreference = "Continue"
  & node scripts/update-from-upstream.ts @args 2>&1 | ForEach-Object {
    $line = "$_"
    if ($Dashboard) {
      $now = Get-Date
      if ($line -match '^\[pool-plan\] (single|double)$') {
        $state = New-PoolProgress ($Matches[1] -eq 'double') $now $ResumeUpdate
      }
      if ($state) {
        if ($line -ne '[pool-tick]') { Read-PoolProgress $state $line $now }
        Show-PoolProgress $state $now
      }
    }
    if ($line -notmatch '^\[pool-(tick|plan|stage|final|check)\]') { Write-Host $line }
  }
  $Code = $LASTEXITCODE
  if ($state) {
    $state.Result = if ($Code -eq 0) { "Complete" } else { "Stopped" }
    Write-Host (Show-PoolProgress $state (Get-Date) -Plain)
  }
  $ErrorActionPreference = "Stop"
  if ($Code -ne 0) {
    Write-Host "Operation stopped. See $Log"
    if (Test-Path -LiteralPath ".t3\pool-updates\pending.json") {
      Write-Host "After fixing the problem, run orbitdesk\sync-upstream.bat --continue to verify again."
      Write-Host "To discard the pending merge, run orbitdesk\sync-upstream.bat --abort."
    }
  }
} finally {
  if ($Dashboard) {
    Close-PoolProgress
    Remove-Item Env:T3_POOL_PROGRESS -ErrorAction SilentlyContinue
  }
  Stop-Transcript | Out-Null
}
exit $Code
