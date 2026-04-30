param(
    [string]$BaseUrl = 'http://localhost:18080',
    [int]$Concurrency = 20,
    [int]$IterationsPerWorker = 50,
    [int]$TimeoutSec = 10
)

$ErrorActionPreference = 'Stop'

function Section([string]$msg) {
    Write-Host ''
    Write-Host ('==== ' + $msg + ' ====') -ForegroundColor Cyan
}

function Check([bool]$cond, [string]$okMsg, [string]$failMsg) {
    if ($cond) {
        Write-Host ('[PASS] ' + $okMsg) -ForegroundColor Green
        return $true
    }
    Write-Host ('[FAIL] ' + $failMsg) -ForegroundColor Red
    return $false
}

function Get-ResponseText($resp) {
    if ($null -eq $resp) { return '' }
    $c = $resp.Content
    if ($c -is [byte[]]) {
        return [System.Text.Encoding]::UTF8.GetString($c)
    }
    return [string]$c
}

function Get-PropValue($obj, [string[]]$names) {
    if ($null -eq $obj) { return $null }
    foreach ($n in $names) {
        $p = $obj.PSObject.Properties | Where-Object { $_.Name -ieq $n } | Select-Object -First 1
        if ($null -ne $p) { return $p.Value }
    }
    return $null
}

function Get-WebUriCounts([string]$base, [string[]]$uris) {
    try {
        $resp = Invoke-WebRequest ($base + '/druid/weburi.json') -UseBasicParsing -Method POST -TimeoutSec $TimeoutSec
        $text = Get-ResponseText $resp
        $obj = $text | ConvertFrom-Json
        if ($resp.StatusCode -ne 200 -or $obj.ResultCode -ne 1 -or $null -eq $obj.Content) {
            return $null
        }

        $map = @{}
        foreach ($u in $uris) { $map[$u] = 0 }

        foreach ($row in $obj.Content) {
            $uriVal = [string](Get-PropValue $row @('URI', 'uri'))
            if ([string]::IsNullOrWhiteSpace($uriVal)) { continue }
            if (-not $map.ContainsKey($uriVal)) { continue }

            $cntVal = Get-PropValue $row @('RequestCount', 'requestCount', 'REQUESTCOUNT', 'Request', 'Count')
            if ($cntVal -ne $null) {
                try { $map[$uriVal] = [int64]$cntVal } catch { }
            }
        }
        return $map
    } catch {
        return $null
    }
}

$base = $BaseUrl.TrimEnd('/')
$targets = @('/api/db/select1', '/api/db/list')
$targetsArg = ($targets -join '|')

if ($Concurrency -lt 1 -or $Concurrency -gt 200) { throw "Concurrency must be in [1,200]" }
if ($IterationsPerWorker -lt 1 -or $IterationsPerWorker -gt 2000) { throw "IterationsPerWorker must be in [1,2000]" }

Section "P-03 Concurrency pressure (workers=$Concurrency, iterPerWorker=$IterationsPerWorker)"
Write-Host "Target base: $base"
Write-Host "Endpoints: $($targets -join ', ')"

Section "Preflight: app reachable"
try {
    $ping = Invoke-RestMethod ($base + '/api/ping') -Method GET -TimeoutSec $TimeoutSec
    $null = Check ($ping.ok -eq $true) 'ping ok' 'ping not ok'
} catch {
    Write-Host ('[FAIL] ping failed: ' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}

$beforeCounts = Get-WebUriCounts $base $targets
if ($beforeCounts -ne $null) {
    Write-Host "weburi counts (before): $($beforeCounts.GetEnumerator() | ForEach-Object { $_.Key + '=' + $_.Value } | Sort-Object | Out-String)".Trim()
} else {
    Write-Host "weburi counts (before): (unavailable, skip delta check)" -ForegroundColor DarkYellow
}

Section "Running jobs"
$sw = [System.Diagnostics.Stopwatch]::StartNew()

$jobs = @()
for ($i = 1; $i -le $Concurrency; $i++) {
    # 注意：PowerShell 5.1 的 Start-Job 参数传递对数组不稳定，这里用分隔符字符串传入，在 Job 内再 split 还原
    $jobs += Start-Job -ArgumentList @($base, $targetsArg, $IterationsPerWorker, $TimeoutSec, $i) -ScriptBlock {
        param($b, $targetsJoined, $iters, $to, $workerId)
        $t = $targetsJoined -split '\|'
        $ok = 0
        $fail = 0
        $failSamples = New-Object System.Collections.Generic.List[string]

        for ($k = 1; $k -le $iters; $k++) {
            $idx = Get-Random -Minimum 0 -Maximum $t.Length
            $url = $b + $t[$idx]
            try {
                $null = Invoke-WebRequest $url -Method GET -UseBasicParsing -TimeoutSec $to
                $ok++
            } catch {
                $fail++
                if ($failSamples.Count -lt 5) {
                    $failSamples.Add(('[w{0}] {1} :: {2}' -f $workerId, $url, $_.Exception.Message))
                }
            }
        }

        [pscustomobject]@{
            worker = $workerId
            ok = $ok
            fail = $fail
            failSamples = $failSamples
        }
    }
}

Wait-Job -Job $jobs | Out-Null
$sw.Stop()

$results = Receive-Job -Job $jobs
Remove-Job -Job $jobs | Out-Null

$totalOk = 0
$totalFail = 0
$samples = New-Object System.Collections.Generic.List[string]
foreach ($r in $results) {
    $totalOk += [int]$r.ok
    $totalFail += [int]$r.fail
    foreach ($s in $r.failSamples) {
        if ($samples.Count -lt 20) { $samples.Add([string]$s) }
    }
}

$total = $totalOk + $totalFail
Write-Host ("Total requests: {0}, ok: {1}, fail: {2}, elapsedMs: {3}" -f $total, $totalOk, $totalFail, $sw.ElapsedMilliseconds)
if ($samples.Count -gt 0) {
    Write-Host "Failure samples (first <=20):" -ForegroundColor Yellow
    $samples | ForEach-Object { Write-Host ('  ' + $_) }
}

$afterCounts = Get-WebUriCounts $base $targets
if ($afterCounts -ne $null) {
    Write-Host "weburi counts (after):  $($afterCounts.GetEnumerator() | ForEach-Object { $_.Key + '=' + $_.Value } | Sort-Object | Out-String)".Trim()
}

Section "Result"
$pass1 = Check ($totalFail -eq 0) 'no request failures' ('has failures: ' + $totalFail)

$pass2 = $true
if ($beforeCounts -ne $null -and $afterCounts -ne $null) {
    $deltaOk = $true
    foreach ($u in $targets) {
        $b0 = [int64]$beforeCounts[$u]
        $a0 = [int64]$afterCounts[$u]
        if ($a0 -le $b0) { $deltaOk = $false }
    }
    $pass2 = Check $deltaOk 'weburi counters increased' 'weburi counters not increased (stat disabled or JSON format changed?)'
} else {
    Write-Host "[WARN] weburi delta check skipped (unavailable)." -ForegroundColor DarkYellow
}

if ($pass1 -and $pass2) {
    Write-Host '[AUTO TEST RESULT] PASS (P-03)' -ForegroundColor Green
    exit 0
}
Write-Host '[AUTO TEST RESULT] FAIL (P-03)' -ForegroundColor Red
exit 1

