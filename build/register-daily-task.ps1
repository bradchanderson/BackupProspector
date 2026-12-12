<#
.SYNOPSIS
  Registers (or updates) a per-user scheduled task that runs build\daily-release.ps1 every day.
  It runs only while you are signed in, so git can push with your saved GitHub sign-in; a missed run starts at next sign-in.
.EXAMPLE
  .\build\register-daily-task.ps1 -At 21:00
.EXAMPLE
  Unregister-ScheduledTask -TaskName 'Backup Prospector daily release'   # remove it
#>
param([string]$At = '21:00', [string]$TaskName = 'Backup Prospector daily release')
$script = Join-Path $PSScriptRoot 'daily-release.ps1'
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$script`"" -WorkingDirectory (Split-Path $PSScriptRoot -Parent)
$trigger = New-ScheduledTaskTrigger -Daily -At $At
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -RunOnlyIfNetworkAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
$principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Description 'Builds and pushes a Backup Prospector release when there are new commits. Log: build\out\daily-release.log' -Force | Out-Null
Get-ScheduledTask -TaskName $TaskName | Get-ScheduledTaskInfo | Select-Object TaskName, NextRunTime
