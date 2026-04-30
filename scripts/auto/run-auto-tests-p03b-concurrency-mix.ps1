param(
    [string]$BaseUrl = 'http://localhost:18080',
    [int]$Concurrency = 20,
    [int]$IterationsPerWorker = 50,
    [int]$TimeoutSec = 10,
    [int]$ReadWeight = 7,
    [int]$WriteWeight = 3,
    [switch]$SkipWebUriDeltaCheck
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

function Get-WebUriCounts([string]$base, [string[]]$uris, [int]$timeoutSec) {
    try {
        $resp = Invoke-WebRequest ($base + '/druid/weburi.json') -UseBasicParsing -Method POST -TimeoutSec $timeoutSec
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

function Percentile([int[]]$arr, [int]$p) {
    if ($null -eq $arr -or $arr.Count -eq 0) { return $null }
    if ($p -lt 0 -or $p -gt 100) { throw "percentile must be in [0,100]" }
    $sorted = $arr | Sort-Object
    $idx = [int][Math]::Ceiling(($p / 100.0) * $sorted.Count) - 1
    if ($idx -lt 0) { $idx = 0 }
    if ($idx -ge $sorted.Count) { $idx = $sorted.Count - 1 }
    return [int]$sorted[$idx]
}

function PrintLatency([string]$name, [int[]]$latMs) {
    if ($null -eq $latMs -or $latMs.Count -eq 0) {
        Write-Host ("{0}: (no samples)" -f $name) -ForegroundColor DarkYellow
        return
    }
    $p50 = Percentile $latMs 50
    $p95 = Percentile $latMs 95
    $p99 = Percentile $latMs 99
    $max = ($latMs | Measure-Object -Maximum).Maximum
    Write-Host ("{0}: n={1}, p50={2}ms, p95={3}ms, p99={4}ms, max={5}ms" -f $name, $latMs.Count, $p50, $p95, $p99, $max)
}

$base = $BaseUrl.TrimEnd('/')
if ($Concurrency -lt 1 -or $Concurrency -gt 200) { throw "Concurrency must be in [1,200]" }
if ($IterationsPerWorker -lt 1 -or $IterationsPerWorker -gt 5000) { throw "IterationsPerWorker must be in [1,5000]" }
if ($ReadWeight -lt 0 -or $WriteWeight -lt 0 -or ($ReadWeight + $WriteWeight) -le 0) { throw "ReadWeight/WriteWeight must be >=0 and sum>0" }

$readEndpoints = @('/api/db/select1', '/api/db/list')
$writeEndpoints = @('/api/db/insert', '/api/db/update', '/api/db/delete')
$allEndpoints = @($readEndpoints + $writeEndpoints)
$allEndpointsArg = ($allEndpoints -join '|')

Section "P-03B Concurrency mix (workers=$Concurrency, iterPerWorker=$IterationsPerWorker, read:write=$ReadWeight`:$WriteWeight)"
Write-Host "Target base: $base"
Write-Host "Endpoints (mix): $($allEndpoints -join ', ')"

Section "Preflight: app reachable + init tables"
try {
    $ping = Invoke-RestMethod ($base + '/api/ping') -Method GET -TimeoutSec $TimeoutSec
    $null = Check ($ping.ok -eq $true) 'ping ok' 'ping not ok'
} catch {
    Write-Host ('[FAIL] ping failed: ' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
try {
    Invoke-RestMethod ($base + '/api/db/init') -Method POST -TimeoutSec $TimeoutSec | Out-Null
} catch {
    Write-Host ('[FAIL] init failed: ' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}

$beforeCounts = $null
if (-not $SkipWebUriDeltaCheck) {
    $beforeCounts = Get-WebUriCounts $base $allEndpoints $TimeoutSec
    if ($beforeCounts -ne $null) {
        Write-Host "weburi counts (before): $($beforeCounts.GetEnumerator() | ForEach-Object { $_.Key + '=' + $_.Value } | Sort-Object | Out-String)".Trim()
    } else {
        Write-Host "weburi counts (before): (unavailable, skip delta check)" -ForegroundColor DarkYellow
    }
}

Section "Running jobs"
$sw = [System.Diagnostics.Stopwatch]::StartNew()

$jobs = @()
for ($i = 1; $i -le $Concurrency; $i++) {
    $jobs += Start-Job -ArgumentList @($base, $allEndpointsArg, $IterationsPerWorker, $TimeoutSec, $i, $ReadWeight, $WriteWeight) -ScriptBlock {
        param($b, $endpointsJoined, $iters, $to, $workerId, $rw, $ww)

        $eps = $endpointsJoined -split '\|'
        $readEps = @('/api/db/select1', '/api/db/list')

        $ok = 0
        $fail = 0
        $opOk = @{ select1 = 0; list = 0; insert = 0; update = 0; delete = 0 }
        $opFail = @{ select1 = 0; list = 0; insert = 0; update = 0; delete = 0 }

        $lat = @{
            select1 = New-Object System.Collections.Generic.List[int]
            list    = New-Object System.Collections.Generic.List[int]
            insert  = New-Object System.Collections.Generic.List[int]
            update  = New-Object System.Collections.Generic.List[int]
            delete  = New-Object System.Collections.Generic.List[int]
        }

        $failSamples = New-Object System.Collections.Generic.List[string]

        # 为避免主键冲突：每个 worker 使用独立 id 段
        $baseId = 100000000 + ($workerId * 100000)
        $nextId = 0
        $liveIds = New-Object System.Collections.Generic.List[long]

        function Track([string]$op, [int]$ms, [bool]$success, [string]$sample) {
            if ($success) {
                $script:ok++
                $script:opOk[$op] = [int]$script:opOk[$op] + 1
            } else {
                $script:fail++
                $script:opFail[$op] = [int]$script:opFail[$op] + 1
                if ($sample -and $script:failSamples.Count -lt 5) { $script:failSamples.Add($sample) }
            }
            if ($ms -ge 0) { $script:lat[$op].Add($ms) }
        }

        for ($k = 1; $k -le $iters; $k++) {
            $pick = Get-Random -Minimum 1 -Maximum ($rw + $ww + 1)
            $doWrite = ($pick -gt $rw)

            if (-not $doWrite) {
                $idx = Get-Random -Minimum 0 -Maximum $readEps.Length
                $ep = $readEps[$idx]
                $op = $(if ($ep -like '*select1') { 'select1' } else { 'list' })
                $url = $b + $ep
                $t0 = [System.Diagnostics.Stopwatch]::StartNew()
                try {
                    $null = Invoke-WebRequest $url -Method GET -UseBasicParsing -TimeoutSec $to
                    $t0.Stop()
                    Track $op ([int]$t0.ElapsedMilliseconds) $true $null
                } catch {
                    $t0.Stop()
                    Track $op ([int]$t0.ElapsedMilliseconds) $false ('[w{0}] {1} :: {2}' -f $workerId, $url, $_.Exception.Message)
                }
                continue
            }

            # 写操作：优先保证有可 update/delete 的 liveIds
            $writeOp = Get-Random -Minimum 1 -Maximum 4  # 1=insert,2=update,3=delete
            if ($liveIds.Count -eq 0 -and $writeOp -ne 1) { $writeOp = 1 }

            if ($writeOp -eq 1) {
                $id = $baseId + $nextId
                $nextId++
                $name = 'p03b_' + $workerId + '_' + $id
                $url = $b + '/api/db/insert'
                $t0 = [System.Diagnostics.Stopwatch]::StartNew()
                try {
                    $null = Invoke-WebRequest $url -Method POST -UseBasicParsing -TimeoutSec $to -Body @{ id = $id; name = $name } -ContentType 'application/x-www-form-urlencoded'
                    $t0.Stop()
                    $liveIds.Add([long]$id) | Out-Null
                    Track 'insert' ([int]$t0.ElapsedMilliseconds) $true $null
                } catch {
                    $t0.Stop()
                    Track 'insert' ([int]$t0.ElapsedMilliseconds) $false ('[w{0}] {1} id={2} :: {3}' -f $workerId, $url, $id, $_.Exception.Message)
                }
            } elseif ($writeOp -eq 2) {
                $rid = $liveIds[(Get-Random -Minimum 0 -Maximum $liveIds.Count)]
                $name = 'p03b_u_' + $workerId + '_' + $rid
                $url = $b + '/api/db/update'
                $t0 = [System.Diagnostics.Stopwatch]::StartNew()
                try {
                    $null = Invoke-WebRequest $url -Method PUT -UseBasicParsing -TimeoutSec $to -Body @{ id = $rid; name = $name } -ContentType 'application/x-www-form-urlencoded'
                    $t0.Stop()
                    Track 'update' ([int]$t0.ElapsedMilliseconds) $true $null
                } catch {
                    $t0.Stop()
                    Track 'update' ([int]$t0.ElapsedMilliseconds) $false ('[w{0}] {1} id={2} :: {3}' -f $workerId, $url, $rid, $_.Exception.Message)
                }
            } else {
                $idx = Get-Random -Minimum 0 -Maximum $liveIds.Count
                $rid = $liveIds[$idx]
                $url = $b + ('/api/db/delete?id=' + $rid)
                $t0 = [System.Diagnostics.Stopwatch]::StartNew()
                try {
                    $null = Invoke-WebRequest $url -Method DELETE -UseBasicParsing -TimeoutSec $to
                    $t0.Stop()
                    $liveIds.RemoveAt($idx)
                    Track 'delete' ([int]$t0.ElapsedMilliseconds) $true $null
                } catch {
                    $t0.Stop()
                    Track 'delete' ([int]$t0.ElapsedMilliseconds) $false ('[w{0}] {1} :: {2}' -f $workerId, $url, $_.Exception.Message)
                }
            }
        }

        # 尽量清理 liveIds（避免残留数据影响后续观察）
        $cleanupFail = 0
        foreach ($rid in $liveIds) {
            $url = $b + ('/api/db/delete?id=' + $rid)
            try { $null = Invoke-WebRequest $url -Method DELETE -UseBasicParsing -TimeoutSec $to } catch { $cleanupFail++ }
        }

        [pscustomobject]@{
            worker = $workerId
            ok = $ok
            fail = $fail
            opOk = $opOk
            opFail = $opFail
            lat_select1 = $lat.select1.ToArray()
            lat_list = $lat.list.ToArray()
            lat_insert = $lat.insert.ToArray()
            lat_update = $lat.update.ToArray()
            lat_delete = $lat.delete.ToArray()
            cleanupFail = $cleanupFail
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
$totalCleanupFail = 0
$samples = New-Object System.Collections.Generic.List[string]
$opOkAll = @{ select1 = 0; list = 0; insert = 0; update = 0; delete = 0 }
$opFailAll = @{ select1 = 0; list = 0; insert = 0; update = 0; delete = 0 }

$latSelect1 = New-Object System.Collections.Generic.List[int]
$latList = New-Object System.Collections.Generic.List[int]
$latInsert = New-Object System.Collections.Generic.List[int]
$latUpdate = New-Object System.Collections.Generic.List[int]
$latDelete = New-Object System.Collections.Generic.List[int]

foreach ($r in $results) {
    $totalOk += [int]$r.ok
    $totalFail += [int]$r.fail
    $totalCleanupFail += [int]$r.cleanupFail
    foreach ($s in $r.failSamples) { if ($samples.Count -lt 20) { $samples.Add([string]$s) } }
    foreach ($k in @($opOkAll.Keys)) { $opOkAll[$k] = [int]$opOkAll[$k] + [int]$r.opOk[$k] }
    foreach ($k in @($opFailAll.Keys)) { $opFailAll[$k] = [int]$opFailAll[$k] + [int]$r.opFail[$k] }
    $r.lat_select1 | ForEach-Object { $latSelect1.Add([int]$_) }
    $r.lat_list    | ForEach-Object { $latList.Add([int]$_) }
    $r.lat_insert  | ForEach-Object { $latInsert.Add([int]$_) }
    $r.lat_update  | ForEach-Object { $latUpdate.Add([int]$_) }
    $r.lat_delete  | ForEach-Object { $latDelete.Add([int]$_) }
}

$total = $totalOk + $totalFail
Write-Host ("Total requests: {0}, ok: {1}, fail: {2}, elapsedMs: {3}" -f $total, $totalOk, $totalFail, $sw.ElapsedMilliseconds)
if ($samples.Count -gt 0) {
    Write-Host "Failure samples (first <=20):" -ForegroundColor Yellow
    $samples | ForEach-Object { Write-Host ('  ' + $_) }
}
if ($totalCleanupFail -gt 0) {
    Write-Host ("[WARN] cleanup delete failures: {0}" -f $totalCleanupFail) -ForegroundColor DarkYellow
}

Section "Per-op summary"
foreach ($k in @('select1','list','insert','update','delete')) {
    $okN = [int]$opOkAll[$k]
    $failN = [int]$opFailAll[$k]
    $n = $okN + $failN
    if ($n -eq 0) { continue }
    $rate = [Math]::Round(($failN * 100.0) / $n, 3)
    Write-Host ("{0}: n={1}, ok={2}, fail={3}, failRate={4}%" -f $k, $n, $okN, $failN, $rate)
}

Section "Latency (ms) percentiles"
PrintLatency 'select1' ($latSelect1.ToArray())
PrintLatency 'list'    ($latList.ToArray())
PrintLatency 'insert'  ($latInsert.ToArray())
PrintLatency 'update'  ($latUpdate.ToArray())
PrintLatency 'delete'  ($latDelete.ToArray())

$afterCounts = $null
if (-not $SkipWebUriDeltaCheck) {
    $afterCounts = Get-WebUriCounts $base $allEndpoints $TimeoutSec
    if ($afterCounts -ne $null) {
        Write-Host "weburi counts (after):  $($afterCounts.GetEnumerator() | ForEach-Object { $_.Key + '=' + $_.Value } | Sort-Object | Out-String)".Trim()
    }
}

Section "Result"
$pass1 = Check ($totalFail -eq 0) 'no request failures' ('has failures: ' + $totalFail)

$pass2 = $true
if (-not $SkipWebUriDeltaCheck -and $beforeCounts -ne $null -and $afterCounts -ne $null) {
    $deltaOk = $true
    foreach ($u in $allEndpoints) {
        $b0 = [int64]$beforeCounts[$u]
        $a0 = [int64]$afterCounts[$u]
        if ($a0 -le $b0) { $deltaOk = $false }
    }
    $pass2 = Check $deltaOk 'weburi counters increased (mixed endpoints)' 'weburi counters not increased for some endpoints (stat disabled or JSON format changed?)'
} elseif (-not $SkipWebUriDeltaCheck) {
    Write-Host "[WARN] weburi delta check skipped (unavailable)." -ForegroundColor DarkYellow
}

if ($pass1 -and $pass2) {
    Write-Host '[AUTO TEST RESULT] PASS (P-03B)' -ForegroundColor Green
    exit 0
}
Write-Host '[AUTO TEST RESULT] FAIL (P-03B)' -ForegroundColor Red
exit 1

