@echo off
rem basalt-use-unbound.bat - switch Basalt to the UNBOUND v1.2 pack
rem and restart the server on it.
copy /Y "%~dp0basalt_config.unbound.json" "%~dp0basalt_config.json" >nul
if errorlevel 1 (
    echo config copy failed - aborting.
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0restart.ps1"
pause
