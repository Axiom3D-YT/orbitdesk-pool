$ErrorActionPreference = "Stop"
Set-Location (Split-Path -Parent $PSScriptRoot)
$Logs = New-Item -ItemType Directory -Force ".t3\pool-updates\logs"
$Log = Join-Path $Logs.FullName ("sync-" + (Get-Date -Format "yyyyMMdd-HHmmss-fff") + "-$PID.log")
Start-Transcript -Path $Log | Out-Null
try {
  $ErrorActionPreference = "Continue"
  & node scripts/update-from-upstream.ts @args 2>&1 | ForEach-Object { Write-Host "$_" }
  $ErrorActionPreference = "Stop"
  $Code = $LASTEXITCODE
  if ($Code -ne 0) {
    Write-Host "Operation stopped. See $Log"
    if (Test-Path -LiteralPath ".t3\pool-updates\pending.json") {
      Write-Host "After fixing the problem, run sync-upstream.bat --continue to verify again."
      Write-Host "To discard the pending merge, run sync-upstream.bat --abort."
    }
  }
} finally {
  Stop-Transcript | Out-Null
}
exit $Code
