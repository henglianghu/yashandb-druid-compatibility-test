param(
    [string]$BaseUrl = 'http://localhost:18080',
    [int]$DurationSec = 60,
    [int]$IntervalMs = 1000,
    [int]$TimeoutSec = 5,
    [string]$DbHost = '',
    [int]$DbPort = 0
)

$ErrorActionPreference = 'Stop'

function Get-Ok($url) {
    try {
        Invoke-RestMethod $url -Method GET -TimeoutSec $TimeoutSec | Out-Null
        return $true
    } catch {
        return $false
    }
}

function Get-TcpProbe($dbHostArg, $dbPortArg) {
    # NOTE: Do not name the parameter "$host" - it conflicts with PowerShell built-in read-only $Host.
    if ([string]::IsNullOrWhiteSpace($dbHostArg) -or $dbPortArg -le 0) { return $null }
    try {
        # Avoid noisy progress output in console.
        $oldProgress = $ProgressPreference
        $ProgressPreference = 'SilentlyContinue'
        try {
            $ok = Test-NetConnection -ComputerName $dbHostArg -Port $dbPortArg -InformationLevel Quiet -WarningAction SilentlyContinue
            return [bool]$ok
        } finally {
            $ProgressPreference = $oldProgress
        }
    } catch {
        return $null
    }
}

$base = $BaseUrl.TrimEnd('/')

Write-Host "== R-01 DB outage & recovery (semi-auto) ==" -ForegroundColor Cyan
Write-Host ("BaseUrl    : {0}" -f $base)
Write-Host ("Duration   : {0}s" -f $DurationSec)
Write-Host ("Interval   : {0}ms" -f $IntervalMs)
Write-Host ("TimeoutSec : {0}" -f $TimeoutSec)
if (-not [string]::IsNullOrWhiteSpace($DbHost) -and $DbPort -gt 0) {
    Write-Host ("DbTarget   : {0}:{1}" -f $DbHost, $DbPort)
}
Write-Host ""

Write-Host "Warmup: /api/ping and /api/db/select1" -ForegroundColor DarkYellow
$ok1 = Get-Ok ($base + '/api/ping')
$ok2 = Get-Ok ($base + '/api/db/select1')
if (-not ($ok1 -and $ok2)) {
    throw "[FAIL] Warmup failed. Ensure app and DB are reachable before running R-01."
}

Write-Host ""
Write-Host "MANUAL STEP: Please stop YashanDB (or block network) now, then wait for failures to appear." -ForegroundColor Yellow
Write-Host "After ~10-20 seconds, start DB again (or unblock network) and keep it running." -ForegroundColor Yellow
Write-Host ""

$start = Get-Date
$endAt = $start.AddSeconds($DurationSec)

$total = 0
$succ = 0
$fail = 0
$firstFailAt = $null
$lastFailAt = $null
$firstRecoverAt = $null
$lastPrintAt = Get-Date
$lastOk = $null
$lastTcpOk = Get-TcpProbe $DbHost $DbPort

while ((Get-Date) -lt $endAt) {
    $total++
    $t = Get-Date
    $ok = Get-Ok ($base + '/api/db/select1')
    $lastOk = $ok
    if ($ok) {
        $succ++
        if ($null -ne $firstFailAt -and $null -eq $firstRecoverAt) {
            $firstRecoverAt = $t
        }
    } else {
        $fail++
        if ($null -eq $firstFailAt) { $firstFailAt = $t }
        $lastFailAt = $t
    }

    # Progress output every ~5 seconds to avoid "silent hang" confusion.
    if ((New-TimeSpan -Start $lastPrintAt -End $t).TotalSeconds -ge 5) {
        $lastPrintAt = $t
        $lastTcpOk = Get-TcpProbe $DbHost $DbPort
        $state = if ($lastOk) { "OK" } else { "FAIL" }
        $tcpText = if ($null -eq $lastTcpOk) { "tcp=NA" } elseif ($lastTcpOk) { "tcp=OK" } else { "tcp=FAIL" }
        Write-Host ("[{0}] probes={1} ok={2} fail={3} last={4} {5}" -f $t.ToString('HH:mm:ss'), $total, $succ, $fail, $state, $tcpText)
    }
    Start-Sleep -Milliseconds $IntervalMs
}

Write-Host ""
Write-Host "== Summary ==" -ForegroundColor Cyan
Write-Host ("Total probes : {0}" -f $total)
Write-Host ("Success      : {0}" -f $succ)
Write-Host ("Fail         : {0}" -f $fail)
Write-Host ("FirstFailAt  : {0}" -f $(if ($firstFailAt) { $firstFailAt.ToString('s') } else { '<none>' }))
Write-Host ("LastFailAt   : {0}" -f $(if ($lastFailAt) { $lastFailAt.ToString('s') } else { '<none>' }))
Write-Host ("FirstRecover : {0}" -f $(if ($firstRecoverAt) { $firstRecoverAt.ToString('s') } else { '<none>' }))

if ($fail -eq 0) {
    Write-Host "[WARN] No failures observed. DB outage may not have been applied." -ForegroundColor Yellow
    exit 0
}

if ($null -eq $firstRecoverAt) {
    Write-Host "[FAIL] Failures observed but no recovery observed within window." -ForegroundColor Red
    exit 1
}

Write-Host "[PASS] Outage observed and recovery observed." -ForegroundColor Green
exit 0

