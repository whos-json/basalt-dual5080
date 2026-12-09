@echo off
rem Starts Basalt with basalt_config.json. Closing this window stops the server: the engine is in a kill-on-close job owned by the server.
title Basalt server - close this window to stop
cd /d "%~dp0"
set "PATH=%~dp0.venv\Lib\site-packages\nvidia\cu13\bin\x86_64;%PATH%"
rem Safety guard: refuse to start if a benchmark is running or the server is already up.
rem Automatic restarts (watchdog / bench orchestrator via restart.ps1) set BASALT_AUTO_RESTART and skip this.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0guard-start.ps1"
if errorlevel 1 (
    echo.
    echo Basalt was NOT started - see the message above.
    pause
    exit /b 1
)
bin\basalt.exe serve --config "%~dp0basalt_config.json" %*
echo.
echo Basalt exited with code %ERRORLEVEL%.
pause
