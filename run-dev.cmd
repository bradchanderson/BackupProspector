@echo off
rem Runs Backup Prospector straight from src\ (no build needed) - use this to try changes.
start "" powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0src\BackupProspector.ps1"
