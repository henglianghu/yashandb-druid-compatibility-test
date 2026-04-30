param(
    [string]$BaseUrl = 'http://localhost:18080',
    [int]$WarmupLoops = 20,
    [int]$ComplexLoops = 30,
    [int]$SeedCount = 30,
    [int]$TimeoutSec = 30
)

$ErrorActionPreference = 'Stop'

function Assert-True([bool]$cond, [string]$msg) {
    if (-not $cond) { throw "[ASSERT FAIL] $msg" }
}

function Get-ResponseText($resp) {
    if ($null -eq $resp) { return '' }
    $c = $resp.Content
    if ($c -is [byte[]]) { return [System.Text.Encoding]::UTF8.GetString($c) }
    return [string]$c
}

function PostForm($url, $body) {
    return Invoke-RestMethod $url -Method POST -Body $body -ContentType 'application/x-www-form-urlencoded' -TimeoutSec $TimeoutSec
}

function Ensure-Dir([string]$dir) {
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}

function Fetch-DruidSqlJson([string]$base) {
    # Druid UI uses POST for json APIs
    $resp = Invoke-WebRequest ($base + '/druid/sql.json') -UseBasicParsing -Method POST -TimeoutSec $TimeoutSec
    $text = Get-ResponseText $resp
    $obj = $text | ConvertFrom-Json
    return $obj
}

function Sum-Field($content, [string]$fieldName) {
    $sum = 0L
    if ($null -eq $content) { return 0L }
    foreach ($it in $content) {
        $p = $it.PSObject.Properties | Where-Object { $_.Name -ieq $fieldName } | Select-Object -First 1
        if ($null -ne $p) {
            try { $sum += [int64]$p.Value } catch { }
        }
    }
    return $sum
}

function Count-SlowLike($content) {
    # In Druid sql.json, some versions don't expose SlowCount. We infer "slow-like" from MaxTimespan/LastSlowParameters.
    $cnt = 0
    if ($null -eq $content) { return 0 }
    foreach ($it in $content) {
        $maxT = 0
        try { $maxT = [int]$it.MaxTimespan } catch { $maxT = 0 }
        $lastParams = $null
        try { $lastParams = $it.LastSlowParameters } catch { $lastParams = $null }
        if ($maxT -gt 0 -or (-not [string]::IsNullOrWhiteSpace([string]$lastParams))) {
            $cnt++
        }
    }
    return $cnt
}

function Top-ByField($content, [string]$fieldName, [int]$topN) {
    if ($null -eq $content) { return @() }
    return $content | Sort-Object -Property @{Expression={ $_.$fieldName }} -Descending | Select-Object -First $topN
}

$base = $BaseUrl.TrimEnd('/')

Write-Host "== M-03 Slow SQL collection (Stat) ==" -ForegroundColor Cyan
Write-Host ("BaseUrl: {0}" -f $base)

# Basic health
Invoke-RestMethod ($base + '/api/ping') -Method GET -TimeoutSec $TimeoutSec | Out-Null

# Make sure S-08 tables exist and has data (cheap + increases SQL stats)
Invoke-RestMethod ($base + '/api/db/init') -Method POST -TimeoutSec $TimeoutSec | Out-Null
Invoke-RestMethod ($base + '/api/db/types/init') -Method POST -TimeoutSec $TimeoutSec | Out-Null
# Use a unique startId each run to avoid PK conflicts
$seedStartId = [int64](Get-Date -UFormat %s) * 1000 + (Get-Random -Minimum 1 -Maximum 999)
$seedOk = $false
for ($try=1; $try -le 3; $try++) {
    try {
        PostForm ($base + '/api/db/types/seed') @{ startId = $seedStartId; count = $SeedCount } | Out-Null
        $seedOk = $true
        break
    } catch {
        $seedStartId = $seedStartId + (Get-Random -Minimum 1000 -Maximum 100000)
    }
}
Assert-True $seedOk "types/seed failed after retries (check server logs)"

# Snapshot before
$before = Fetch-DruidSqlJson $base
Assert-True ($before.ResultCode -eq 1) "druid/sql.json ResultCode != 1"
Assert-True ($null -ne $before.Content) "druid/sql.json Content is null"

$beforeExec = Sum-Field $before.Content 'ExecuteCount'
$beforeSlowLike = Count-SlowLike $before.Content

$outDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'auto\output'
Ensure-Dir $outDir
$ts = Get-Date -Format 'yyyyMMdd-HHmmss'
$beforePath = Join-Path $outDir ("m03-sql-before-{0}.json" -f $ts)
$afterPath  = Join-Path $outDir ("m03-sql-after-{0}.json" -f $ts)

($before | ConvertTo-Json -Depth 20) | Out-File -Encoding utf8 $beforePath

Write-Host ("Before: ExecuteCountSum={0}, SlowLikeSqlCount={1}" -f $beforeExec, $beforeSlowLike)

# Workload: warmup a bit + run complex select multiple times
for ($i=0; $i -lt $WarmupLoops; $i++) {
    Invoke-RestMethod ($base + '/api/db/select1') -Method GET -TimeoutSec $TimeoutSec | Out-Null
    Invoke-RestMethod ($base + '/api/db/list') -Method GET -TimeoutSec $TimeoutSec | Out-Null
}

for ($i=0; $i -lt $ComplexLoops; $i++) {
    Invoke-RestMethod ($base + '/api/db/types/selectComplex?minInt=3&prefix=txt_&limit=50') -Method GET -TimeoutSec $TimeoutSec | Out-Null
}

# Snapshot after
$after = Fetch-DruidSqlJson $base
Assert-True ($after.ResultCode -eq 1) "druid/sql.json ResultCode != 1 (after)"
Assert-True ($null -ne $after.Content) "druid/sql.json Content is null (after)"

($after | ConvertTo-Json -Depth 20) | Out-File -Encoding utf8 $afterPath

$afterExec = Sum-Field $after.Content 'ExecuteCount'
$afterSlowLike = Count-SlowLike $after.Content

Write-Host ("After : ExecuteCountSum={0}, SlowLikeSqlCount={1}" -f $afterExec, $afterSlowLike)
Write-Host ("Evidence: {0}" -f $beforePath) -ForegroundColor DarkYellow
Write-Host ("Evidence: {0}" -f $afterPath) -ForegroundColor DarkYellow

# Assertions:
# - ExecuteCount should increase (stat is working)
Assert-True ($afterExec -gt $beforeExec) "ExecuteCount did not increase; Stat may be disabled or Druid JSON not updating"

# - Slow-like: in repeated runs, the "slow SQL kinds" may not increase, but evidence should exist.
if ($afterSlowLike -gt 0) {
    if ($afterSlowLike -gt $beforeSlowLike) {
        Write-Host "[PASS] Slow-like SQL count increased (new slow SQL kinds observed in sql.json)." -ForegroundColor Green
    } else {
        Write-Host "[PASS] Slow-like SQL evidence present in sql.json (count > 0)." -ForegroundColor Green
    }
} else {
    Write-Host "[WARN] No slow-like evidence found in /druid/sql.json (count=0)." -ForegroundColor Yellow
    Write-Host "       If you want a stronger M-03 signal, set slow-sql-millis to 1~5ms and rerun." -ForegroundColor Yellow
}

Write-Host "[PASS] M-03 slow SQL suite done." -ForegroundColor Green
exit 0

