@echo off
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0prepare_pico_env.ps1"
exit /b %errorlevel%
