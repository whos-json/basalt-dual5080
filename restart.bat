@echo off
rem Restarts the Basalt server: stops the running one, then starts it fresh from basalt_config.json.
rem All logic lives in restart.ps1; this is just a double-clickable / callable entry point.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0restart.ps1"
echo.
pause
