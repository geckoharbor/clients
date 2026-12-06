@echo off
rem GeckoHarbor Desktop Backup: install for this Windows user (double-click).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0GeckoHarbor-Backup.ps1" -Install
echo.
pause
