@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\app-control.ps1" start
exit /b %errorlevel%
