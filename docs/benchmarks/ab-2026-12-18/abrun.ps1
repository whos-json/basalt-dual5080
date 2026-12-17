# A/B driver: holds C:\ed-uat\model.lock (benchmark sessions wait on it), restarts Basalt per variant, runs abbench.py.
# usage: abrun.ps1 -Variants name1,name2   (each = scratchpad\variants\<name>.json, a full basalt config)
param([string[]]$Variants, [switch]$Build,[string]$Restore = "$HOME\Downloads\basalt\basalt_config_abliterated.json")
$ErrorActionPreference = 'Stop'
$Variants = $Variants -split ','
$S = $PSScriptRoot; $B = "$HOME\Downloads\basalt"; $lock = 'C:\ed-uat\model.lock'
$rlog = 'C:\research\local-only\basalt-restarts.log'
$flag = "$env:LOCALAPPDATA\basalt-automation\restart-in-progress.lock"   # keeps the watchdog's hands off
$py = "$B\.venv\Scripts\python.exe"
$env:BASALT_AUTO_RESTART = '1'

while ($true) { try { New-Item -ItemType Directory $lock -ErrorAction Stop | Out-Null; break } catch { Start-Sleep 5 } }
"$PID" | Set-Content "$lock\pid"
Write-Host "[ab] lock held by $PID $(Get-Date -Format o)"
$cfgBak = Get-Content "$B\basalt_config_abliterated.json" -Raw   # basalt_config.json is the abliterated model now

function Restart-With($cfgPath, $label) {
    New-Item -ItemType File $flag -Force | Out-Null
    $t0 = Get-Date -Format o
    Copy-Item $cfgPath "$B\basalt_config.json" -Force
    & powershell -NoProfile -ExecutionPolicy Bypass -File "$B\restart.ps1" | Out-Host
    $ok = $false
    for ($i = 0; $i -lt 120 -and -not $ok; $i++) {
        New-Item -ItemType File $flag -Force | Out-Null
        try {
            $b = '{"model":"basalt","messages":[{"role":"user","content":"hi"}],"max_tokens":4}'
            Invoke-RestMethod -Uri http://127.0.0.1:8080/v1/chat/completions -Method Post -Body $b -ContentType 'application/json' -TimeoutSec 60 | Out-Null
            $ok = $true
        } catch { Start-Sleep 5 }
    }
    "$t0 .. $(Get-Date -Format o)  restart by basalt-ab-tuning: $label ($(Get-Content $cfgPath -Raw | ConvertFrom-Json | ConvertTo-Json -Compress -Depth 5))" | Add-Content $rlog
    return $ok
}

try {
    if ($Build) {
        New-Item -ItemType File $flag -Force | Out-Null
        "$(Get-Date -Format o) .. (until the first variant line below)  server stopped by basalt-ab-tuning for a rebuild" | Add-Content $rlog
        Get-CimInstance Win32_Process -Filter "Name='basalt.exe'" | Where-Object { $_.CommandLine -match 'serve\s+--config' } |
            ForEach-Object { taskkill /PID $_.ProcessId /T /F | Out-Null }
        # the engine can outlive its launcher for a moment, and it holds bin\basalt.exe open: the link needs it gone
        for ($i = 0; $i -lt 60 -and (Get-Process basalt -ErrorAction SilentlyContinue); $i++) {
            Get-Process basalt -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$B\bin\*" } | Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep 1
        }
        $env:PATH = "$B\.venv\Scripts;$env:PATH"
        $keep = Start-Job { while ($true) { New-Item -ItemType File $using:flag -Force | Out-Null; Start-Sleep 60 } }
        cmake -S $B -B "$B\build" -G "Visual Studio 17 2022" -T "cuda=$env:CUDA_PATH" *> "$B\logs\build-merge.log"
        if ($LASTEXITCODE -eq 0) { cmake --build "$B\build" --config Release --parallel 4 *>> "$B\logs\build-merge.log" }
        $rc = $LASTEXITCODE; Stop-Job $keep; Remove-Job $keep
        Write-Host "[ab] build exit $rc"
        if ($rc -ne 0) { throw "build failed, see logs\build-merge.log" }
    }
    foreach ($v in $Variants) {
        if (-not (Restart-With "$S\variants\$v.json" $v)) { Write-Host "[ab] $v did not come up"; "{`"label`":`"$v`",`"error`":`"no start`"}" | Add-Content "$S\results.jsonl"; continue }
        New-Item -ItemType File $flag -Force | Out-Null
        & $py -I "$S\abbench.py" $v "$S\long.txt" "$S\results.jsonl"
        try { Invoke-RestMethod http://127.0.0.1:8080/metrics -TimeoutSec 10 | ConvertTo-Json -Depth 8 | Set-Content "$S\metrics-$v.json" } catch {}
    }
} finally {
    Restart-With $Restore 'restore live config' | Out-Null
    Set-Content "$B\basalt_config.json" $cfgBak -NoNewline
    Remove-Item $flag -Force -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force $lock
    Write-Host "[ab] done, lock released $(Get-Date -Format o)"
}
