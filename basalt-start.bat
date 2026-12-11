@echo off
rem basalt-start.bat - idempotent server starter: double-click any time.
rem If Basalt is already listening on 8080 it does nothing; otherwise it
rem hands off to start.bat (which runs the normal guard + server window).
setlocal
set "ROOT=%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$l = @(Get-NetTCPConnection -LocalPort 8080 -State Listen -ErrorAction SilentlyContinue); if ($l.Count -gt 0) { exit 1 } else { exit 0 }"
if errorlevel 1 (
    echo Basalt is already running on port 8080 - nothing to do.
    pause
    exit /b 0
)
call "%ROOT%start.bat"
