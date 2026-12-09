# restart.ps1 - stop the running Basalt server and start it fresh from basalt_config.json.
#
# Safe by design:
#   * Only touches the "basalt.exe serve --config" launcher process tree (serve launcher
#     -> python serve.server -> engine). Unrelated processes are never touched.
#   * Waits for the old server to fully exit and port 8080 to be released before relaunching,
#     so the new instance doesn't collide with VRAM/port still held by the old one.
#   * Relaunches via start.bat (same path the user launches by hand), so the server runs in its
#     own window and "close the window to stop" keeps working.
#
# Usage:  powershell -NoProfile -ExecutionPolicy Bypass -File restart.ps1
# Exit 0 = server is responding; 1 = something went wrong (message printed).

$ErrorActionPreference = 'Stop'
$root      = $PSScriptRoot
$cfg       = Join-Path $root 'basalt_config.json'
$startBat  = Join-Path $root 'start.bat'
$healthUrl = 'http://127.0.0.1:8080/metrics'
$port      = 8080

function Get-ServerRoots {
    # The serve launcher: basalt.exe whose command line is "serve --config". The engine is
    # "basalt.exe --serve --model ..." (no --config), so it is not matched here - it dies with
    # the tree anyway.
    Get-CimInstance Win32_Process -Filter "Name='basalt.exe'" |
        Where-Object { $_.CommandLine -match 'serve\s+--config' } |
        Select-Object -ExpandProperty ProcessId
}

function Wait-ServerGone {
    param([int]$TimeoutSec = 40)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        $proc = Get-Process -Name 'basalt' -ErrorAction SilentlyContinue
        $list = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue
        if (-not $proc -and -not $list) { return $true }
        Start-Sleep -Milliseconds 500
    }
    return $false
}

# --- show what we're about to launch -------------------------------------------------------
if (Test-Path $cfg) {
    try {
        $c = (Get-Content $cfg -Raw | ConvertFrom-Json).models[0]
        Write-Host ("[restart] config: max-context={0} max-running={1} gpu={2} mode={3} kv={4}" -f `
            $c.'max-context', $c.'max-running', $c.gpu, $c.'gpu-mode', $c.kv)
    } catch { Write-Host "[restart] (could not parse $cfg)" }
} else {
    Write-Host "[restart] ERROR: $cfg not found"; exit 1
}

# --- 1. stop ---------------------------------------------------------------------------------
$roots = @(Get-ServerRoots)
if ($roots.Count -gt 0) {
    Write-Host "[restart] stopping Basalt server (launcher PID: $($roots -join ', '))"
    foreach ($p in $roots) { taskkill /PID $p /T /F 2>$null | Out-Null }
    if (-not (Wait-ServerGone)) {
        Write-Host "[restart] WARNING: server did not fully exit in time; forcing any leftover engine down"
        Get-CimInstance Win32_Process -Filter "Name='basalt.exe'" |
            Where-Object { $_.CommandLine -match '--serve' } |
            ForEach-Object { taskkill /PID $_.ProcessId /F 2>$null | Out-Null }
        Start-Sleep -Seconds 2
    }
} else {
    Write-Host "[restart] no running Basalt server found"
}

# --- 2. give the driver a moment to reclaim VRAM --------------------------------------------
Start-Sleep -Seconds 2

# --- 3. start fresh in its own window -------------------------------------------------------
if (-not (Test-Path $startBat)) {
    Write-Host "[restart] ERROR: $startBat not found"; exit 1
}
$env:BASALT_AUTO_RESTART = '1'   # guard-start.ps1 (called by start.bat) skips its checks for automatic restarts
Start-Process -FilePath $startBat -WorkingDirectory $root
Write-Host "[restart] launched a new Basalt server window via start.bat"

# --- 4. wait for it to respond --------------------------------------------------------------
$sw = [Diagnostics.Stopwatch]::StartNew()
$timeoutSec = 150
$seenProcess = $false
while ($sw.Elapsed.TotalSeconds -lt $timeoutSec) {
    $proc = Get-Process -Name 'basalt' -ErrorAction SilentlyContinue
    if ($proc) {
        $seenProcess = $true
    } elseif ($seenProcess) {
        # It was running and is now gone: a real startup crash, not the launch race.
        Write-Host "[restart] ERROR: Basalt process exited during startup - check the server window / engine.log"
        exit 1
    }
    # No process observed yet: start.bat still needs a moment to spawn basalt.exe, so keep waiting.
    try {
        $m = Invoke-RestMethod -Uri $healthUrl -TimeoutSec 3
        if ($m.engine) {
            Write-Host ("[restart] server is up: max_context={0} batch_slots={1} kv={2} version={3}" -f `
                $m.engine.max_context, $m.engine.batch_slots, $m.engine.kv, $m.engine.version)
            exit 0
        }
    } catch { }
    Start-Sleep -Seconds 2
}
Write-Host "[restart] WARNING: server did not respond within ${timeoutSec}s - it may still be loading; check engine.log"
exit 1
