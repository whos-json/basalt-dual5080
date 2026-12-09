# guard-start.ps1 - called by start.bat BEFORE it launches the server.
# Purpose: stop a MANUAL start.bat from colliding with a running benchmark or an already-running
# server (the exact thing that cancelled a bench trial earlier: a manual server load ate the RAM a
# 128K prefill needed). Exits 0 = safe to start; exits 1 = do NOT start (message printed).
#
# Automatic restarts (the watchdog / bench orchestrator calling restart.ps1) set BASALT_AUTO_RESTART=1
# and are skipped entirely, so this guard can never block an unattended recovery.

# Automatic restart -> never block.
if ($env:BASALT_AUTO_RESTART) { exit 0 }

function Has-BenchActive {
    $bench = @(Get-Process -Name 'basalt-bench' -ErrorAction SilentlyContinue)
    if ($bench.Count -gt 0) { return $true }
    $orch = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -match 'run-bench-orchestrator|run-confirm-orchestrator|bench-trials|confirm-trials' })
    if ($orch.Count -gt 0) { return $true }
    return $false
}

# 1. A benchmark/orchestrator is active -> the GPUs+RAM are busy; starting now would collide.
if (Has-BenchActive) {
    Write-Host ''
    Write-Host '  A Basalt BENCHMARK is running right now.' -ForegroundColor Yellow
    Write-Host '  The GPUs and RAM are busy; starting the server now would collide with it'
    Write-Host '  (and could cancel the trial). The server restarts ITSELF when the bench ends.'
    Write-Host '  => Please WAIT. You do not need to start anything by hand.'
    exit 1
}

# 2. Server already running -> don't start a duplicate.
$listen = @(Get-NetTCPConnection -LocalPort 8080 -State Listen -ErrorAction SilentlyContinue)
$serve  = @(Get-CimInstance Win32_Process -Filter "Name='basalt.exe'" |
    Where-Object { $_.CommandLine -match 'serve\s+--config' })
if ($listen.Count -gt 0 -or $serve.Count -gt 0) {
    Write-Host ''
    Write-Host '  The Basalt server is ALREADY RUNNING at http://127.0.0.1:8080.' -ForegroundColor Green
    Write-Host '  No need to start another. (To restart it, run restart.ps1 instead.)'
    exit 1
}

# 3. Safe to start.
exit 0