@echo off
rem basalt-stop.bat - stops the Basalt server (kills the serve process tree).
powershell -NoProfile -ExecutionPolicy Bypass -Command "$roots = @(Get-CimInstance Win32_Process -Filter 'Name=''basalt.exe''' | Where-Object { $_.CommandLine -match 'serve --config' } | Select-Object -ExpandProperty ProcessId); if ($roots.Count -eq 0) { Write-Host 'Basalt is not running.'; exit 0 }; foreach ($p in $roots) { taskkill /PID $p /T /F 2>$null | Out-Null }; Write-Host ('stopped server tree: ' + ($roots -join ', '))"
pause
