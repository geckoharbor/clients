@echo off
rem GeckoHarbor Desktop Backup: remove the task and the saved NAS password. Backups on the NAS stay.
if exist "%LOCALAPPDATA%\GeckoHarbor\Backup\GeckoHarbor-Backup.ps1" (
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%LOCALAPPDATA%\GeckoHarbor\Backup\GeckoHarbor-Backup.ps1" -Uninstall
) else (
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0GeckoHarbor-Backup.ps1" -Uninstall
)
pause
