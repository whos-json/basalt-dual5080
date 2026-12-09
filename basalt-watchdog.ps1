# basalt-watchdog.ps1 - keepalive for the Basalt server. Designed to be invoked every minute by a
# Windows scheduled task, so it survives agent-session disconnects and reboots. Each run is a single
# check; it NEVER does LLM inference, so it is safe to run at any time.
# The task runs it through basalt-watchdog-hidden.vbs (wscript) so the per-minute fire allocates no
# visible console: powershell -WindowStyle Hidden alone still flashes, because conhost is attached
# at process creation, before the flag takes effect.
#
# Logic per run:
#   1. If a bench/orchestrator is active (basalt-bench.exe, or a powershell running the bench
#      orchestrator / trial scripts) -> the server is intentionally down; do NOT interfere.
#   2. Else if a restart is already in progress (flag file) -> skip (let it finish).
#   3. Else if the server is up (port 8080 listening) -> healthy; do nothing.
#   4. Else (server down, no bench) -> restart it via restart.ps1 and log.
#
# State/logs live in %LOCALAPPDATA%\basalt-automation so the repo stays clean.

$ErrorActionPreference = 'Continue'
$root     = $PSScriptRoot
$autoDir  = Join-Path $env:LOCALAPPDATA 'basalt-automation'
$log      = Join-Path $autoDir 'watchdog.log'
$flagDir  = $autoDir
$restartFlag = Join-Path $flagDir 'restart-in-progress.lock'
$port     = 8080
$metricsUrl = "http://127.0.0.1:$port/metrics"
$restartPs1 = Join-Path $root 'restart.ps1'

if (-not (Test-Path $autoDir)) { New-Item -ItemType Directory -Path $autoDir -Force | Out-Null }

function Log {
    param([string]$m)
    try { "[$(Get-Date -Format o)] $m" | Out-File $log -Append -Encoding utf8 } catch {}
}

function Test-BenchActive {
    # A bench is "active" if the bench binary is running, or a powershell is running the bench /
    # orchestrator scripts. Process-based detection means there is no stale-lock to wait out: if the
    # orchestrator dies, its process disappears and the watchdog takes over promptly.
    $bench = @(Get-Process -Name 'basalt-bench' -ErrorAction SilentlyContinue)
    if ($bench.Count -gt 0) { return $true }
    $orch = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -match 'run-bench-orchestrator|run-confirm-orchestrator|bench-trials|confirm-trials' })
    if ($orch.Count -gt 0) { return $true }
    return $false
}

function Test-ServerUp {
    # The python server binds port 8080 early (before the engine finishes loading), so "port listening"
    # is the right signal for "a server instance exists and is coming up / running". We only restart when
    # nothing is listening at all.
    $listen = @(Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)
    if ($listen.Count -gt 0) { return $true }
    # Fallback: a serve launcher process exists even if the port is momentarily free.
    $proc = @(Get-CimInstance Win32_Process -Filter "Name='basalt.exe'" |
        Where-Object { $_.CommandLine -match 'serve\s+--config' })
    if ($proc.Count -gt 0) { return $true }
    return $false
}

# --- 1. bench active? ---------------------------------------------------------------------------
if (Test-BenchActive) {
    # silent: benches intentionally stop the server; interfering would corrupt the trial.
    exit 0
}

# --- 2. restart already in progress? ------------------------------------------------------------
if (Test-Path $restartFlag) {
    $age = (Get-Date) - (Get-Item $restartFlag).LastWriteTime
    if ($age.TotalMinutes -lt 10) { exit 0 }          # a restart is mid-flight; let it finish
    Remove-Item $restartFlag -Force -ErrorAction SilentlyContinue   # stale flag; clear it
}

# --- 3. server healthy? -------------------------------------------------------------------------
if (Test-ServerUp) { exit 0 }

# --- 4. server down and no bench -> restart -----------------------------------------------------
Log 'server DOWN and no bench active; restarting via restart.ps1'
New-Item -ItemType File -Path $restartFlag -Force | Out-Null
try {
    if (-not (Test-Path $restartPs1)) {
        Log "restart.ps1 not found at $restartPs1; cannot restart"
    } else {
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $restartPs1 2>&1
        $code = $LASTEXITCODE
        foreach ($line in @($out)) { if ("$line".Trim()) { Log "restart: $line" } }
        Log "restart.ps1 exit=$code"
        if ($code -ne 0) { Log 'WARNING: restart reported failure; will retry on next tick' }
    }
} catch {
    Log "restart threw: $($_.Exception.Message)"
} finally {
    Remove-Item $restartFlag -Force -ErrorAction SilentlyContinue
}
exit 0