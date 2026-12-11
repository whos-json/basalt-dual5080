@echo off
rem basalt-use-stock.bat - switch Basalt to the STOCK Qwen4-35B-A3B-NVFP4 pack
rem and restart the server on it.
copy /Y "%~dp0basalt_config.before-unbound.json" "%~dp0basalt_config.json" >nul
if errorlevel 1 (
    echo config copy failed - aborting.
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0restart.ps1"
pause
