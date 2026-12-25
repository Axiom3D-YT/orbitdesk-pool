# Presentation only. The updater owns the exit code and all Git operations.
function New-PoolProgress([bool]$Baseline, [datetime]$Start, [bool]$Resume) {
  $steps = [ordered]@{ "Check branches" = 8 }
  if (!$Resume) { $steps["Prepare checkout"] = 55 }
  $steps["Merge and validate"] = 8
  $verify = [ordered]@{
    "Install dependencies" = 130
    "Pool and Antigravity tests" = 110
    "Changed-file checks" = 640
    "Build desktop" = 130
    "Desktop launch test" = 30
  }
  foreach ($key in $verify.Keys) { $steps[$key] = $verify[$key] }
  if ($Baseline) {
    $steps["Prepare rollback checkout"] = 55
    foreach ($key in $verify.Keys) { $steps["Rollback / $key"] = $verify[$key] }
  }
  $steps["Publish both branches"] = 10
  $steps["Activate and clean up"] = 12
  return @{
    Steps=$steps; Index=0; Start=$Start; Since=$Start; Prefix=""; Detail=""
    Actual=-1; LastDraw=[datetime]::MinValue; Result=""; FailedCheck=""
  }
}

function Set-PoolStage($State, [string]$Name, [datetime]$Now) {
  $index = [array]::IndexOf(@($State.Steps.Keys), $Name)
  if ($index -le $State.Index) { return }
  $State.Index = $index
  $State.Since = $Now
  $State.Actual = -1
  $State.Detail = ""
  $State.LastDraw = [datetime]::MinValue
}

function Read-PoolProgress($State, [string]$Line, [datetime]$Now) {
  $prefix = $State.Prefix
  switch -Regex ($Line) {
    '^Preparing the first rollback build' {
      $State.Prefix = "Rollback / "
      Set-PoolStage $State "Prepare rollback checkout" $Now
    }
    '^Updating files:\s+(\d+)%' {
      $percent = [int]$Matches[1]
      if (@($State.Steps.Keys)[$State.Index] -like '*checkout') { $State.Actual = $percent }
    }
    '^Isolated candidate:' { Set-PoolStage $State "Merge and validate" $Now }
    '^Progress: resolved \d+,.*added (\d+)' {
      $added = $Matches[1]
      if (@($State.Steps.Keys)[$State.Index] -like '*Install dependencies') { $State.Detail = "$added packages added" }
    }
    '^\[pool-check\] (.+)$' { $State.Detail = "Check " + $Matches[1] }
    '^> vp (.+?)\s{2,}(FAIL|TIMEOUT)\s+' { $State.FailedCheck = $Matches[1] }
    '^\[pool-stage\] (.+)$' { Set-PoolStage $State ($prefix+$Matches[1]) $Now }
    '^\[pool-final\] (.+)$' { Set-PoolStage $State $Matches[1] $Now }
    '^Verified and published |^Already verified and published' { $State.Result = 'Complete' }
    '^Operation stopped\.|^\[.*\] ERROR .*pool\.update' { $State.Result = 'Stopped' }
  }
}

function Show-PoolProgress($State, [datetime]$Now, [switch]$Plain) {
  if (($Now - $State.LastDraw).TotalMilliseconds -lt 900 -and !$State.Result) { return }
  $State.LastDraw = $Now
  $keys = @($State.Steps.Keys)
  $name = $keys[$State.Index]
  $seconds = [math]::Max(0.0, ($Now - $State.Since).TotalSeconds)
  $weight = $State.Steps[$name]
  $task = if ($State.Actual -ge 0) { $State.Actual } else { [math]::Min(95.0, [math]::Floor(100*$seconds/$weight)) }
  $total = ($State.Steps.Values | Measure-Object -Sum).Sum
  $done = 0
  for ($i=0; $i -lt $State.Index; $i++) { $done += $State.Steps[$keys[$i]] }
  $fraction = $done + $task*$weight/100
  $percent = [math]::Min(99.0, [math]::Floor(100*$fraction/$total))
  $elapsed = ($Now-$State.Start).ToString('hh\:mm\:ss')
  $eta = 'about ' + [math]::Max(1.0, [math]::Ceiling(($total-$fraction)/60)) + ' min left'
  $detail = $State.Detail
  if ($State.FailedCheck) { $detail += " | Failed: " + $State.FailedCheck }
  if ($State.Result) {
    $eta = $State.Result
    if ($State.Result -eq 'Complete') { $percent=100; $task=100 }
  } elseif ($seconds -ge $weight -and $State.Actual -lt 0) {
    $eta = "Over estimate | remaining tasks ~" + [math]::Ceiling(($total-$done-$weight)/60) + " min"
  }
  $overall = "$percent% estimated  |  $elapsed elapsed  |  $eta"
  $sub = "Step $($State.Index+1)/$($keys.Count)  |  $name"
  $label = if ($State.Actual -ge 0) { "$task%" } else { "~$task%" }
  $status = "$label  |  $([timespan]::FromSeconds($seconds).ToString('hh\:mm\:ss'))  $detail"
  if ($Plain) { return "T3 Pool   $overall`n$sub   $status" }
  Write-Progress -Id 31 -Activity "T3 Pool update" -Status $overall -PercentComplete $percent
  Write-Progress -Id 32 -ParentId 31 -Activity $sub -Status $status -PercentComplete $task
}

function Close-PoolProgress {
  Write-Progress -Id 32 -ParentId 31 -Activity 'Task' -Completed
  Write-Progress -Id 31 -Activity 'T3 Pool update' -Completed
}
