param(
    [string]$BaseUrl = 'http://localhost:18080',
    [int]$HoldMs = 15000,
    [int]$HoldConcurrency = 32,
    [int]$TimeoutSec = 10
)

$ErrorActionPreference = 'Stop'

function Assert-True($cond, $msg) {
    if (-not $cond) { throw $msg }
}

function Invoke-Get($url) {
    Invoke-RestMethod $url -Method GET -TimeoutSec $TimeoutSec
}

function Assert-HoldEndpoint($base) {
    $u = $base + '/api/db/hold?ms=0'
    try {
        $r = Invoke-RestMethod $u -Method GET -TimeoutSec $TimeoutSec
        if ($null -eq $r) { throw "Empty response" }
        if ($r.ok -ne $true) { throw "ok!=true" }
        return
    } catch {
        $msg = $_.Exception.Message
        if ($msg -match '\(404\)') {
            throw "[FAIL] /api/db/hold not found (404). You are running an old app build. Please rebuild and restart the Spring Boot app, then rerun P-04."
        }
        throw ("[FAIL] /api/db/hold preflight failed: {0}" -f $msg)
    }
}

$base = $BaseUrl.TrimEnd('/')

Write-Host "== P-04 Pool exhaustion / maxWait behavior ==" -ForegroundColor Cyan
Write-Host ("BaseUrl         : {0}" -f $base)
Write-Host ("HoldMs          : {0}" -f $HoldMs)
Write-Host ("HoldConcurrency : {0}" -f $HoldConcurrency)

# Preflight
Invoke-Get ($base + '/api/ping') | Out-Null
Invoke-Get ($base + '/api/db/select1') | Out-Null
Assert-HoldEndpoint $base

$holdUrl = $base + "/api/db/hold?ms=$HoldMs"

Write-Host ("Starting hold requests: {0}" -f $holdUrl) -ForegroundColor DarkYellow

$jobs = @()
for ($i = 0; $i -lt $HoldConcurrency; $i++) {
    $jobs += Start-Job -ArgumentList @($holdUrl, $TimeoutSec) -ScriptBlock {
        param($u, $t)
        try {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            Invoke-RestMethod $u -Method GET -TimeoutSec $t | Out-Null
            $sw.Stop()
            return @{ ok = $true; elapsedMs = $sw.ElapsedMilliseconds }
        } catch {
            return @{ ok = $false; err = $_.Exception.Message }
        }
    }
}

Start-Sleep -Milliseconds 800

# While holds are in-flight, attempt extra operations and expect at least one to fail or be slow (waiting for connection).
Write-Host "Probing while pool is under pressure." -ForegroundColor DarkYellow

$probe = @{
    select1 = @{ ok = $null; elapsedMs = 0; err = $null }
}

foreach ($k in @('select1')) {
    $u = $base + '/api/db/select1'
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        Invoke-RestMethod $u -Method GET -TimeoutSec $TimeoutSec | Out-Null
        $probe[$k].ok = $true
    } catch {
        $probe[$k].ok = $false
        $probe[$k].err = $_.Exception.Message
    } finally {
        $sw.Stop()
        $probe[$k].elapsedMs = $sw.ElapsedMilliseconds
    }
}

Write-Host ("Probe select1: ok={0}, elapsedMs={1}, err={2}" -f $probe.select1.ok, $probe.select1.elapsedMs, $probe.select1.err)

# Wait holds done
Write-Host "Waiting holds to finish." -ForegroundColor DarkYellow
$jobResults = Receive-Job -Job $jobs -Wait
Remove-Job -Job $jobs -Force | Out-Null

# Postflight: service should recover
Invoke-Get ($base + '/api/db/select1') | Out-Null

# Sanity: holds should not all be 404/instant failures.
$holdOkCount = @($jobResults | Where-Object { $_.ok -eq $true }).Count
Write-Host ("Hold job ok count: {0}/{1}" -f $holdOkCount, $HoldConcurrency)
Assert-True ($holdOkCount -ge [Math]::Max(1, [int]($HoldConcurrency / 4))) "[FAIL] Too few hold requests succeeded. Check that /api/db/hold is reachable and TimeoutSec is not too small."

# Pass criteria: under pressure, at least one probe either failed (timeout / 5xx) OR was significantly delayed.
$slowThresholdMs = [Math]::Min($HoldMs, 4000)
$pressureObserved = ($probe.select1.ok -eq $false) -or ($probe.select1.elapsedMs -ge $slowThresholdMs)

Assert-True $pressureObserved "[FAIL] No pressure observed. Either pool is large, maxWait is high, or hold did not occupy connections."

Write-Host "[PASS] P-04 pool exhaustion behavior observed (delay/failure under pressure + recovery)." -ForegroundColor Green
exit 0

