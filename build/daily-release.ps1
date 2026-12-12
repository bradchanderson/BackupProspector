<#
.SYNOPSIS
  Run by the "Backup Prospector daily release" scheduled task (see build\register-daily-task.ps1).
  Builds and pushes a release only when there are commits since the last one, and logs to build\out\daily-release.log.
#>
$log = Join-Path $PSScriptRoot 'out\daily-release.log'
New-Item -ItemType Directory (Split-Path $log) -Force | Out-Null
Start-Transcript $log -Append | Out-Null
$code = 0
try { & (Join-Path $PSScriptRoot 'build.ps1') -Release -Push -SkipIfUnchanged }
catch { Write-Host "FAILED: $_"; $code = 1 }
finally { Stop-Transcript | Out-Null }
exit $code
