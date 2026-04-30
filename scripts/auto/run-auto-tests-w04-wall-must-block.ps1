param(
    [string]$BaseUrl = 'http://localhost:18080',
    [string]$SqlFile = '',
    [int]$TimeoutSec = 10,
    [switch]$StopOnFirstFail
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

function PostForm($url, $body) {
    return Invoke-RestMethod $url -Method POST -Body $body -ContentType 'application/x-www-form-urlencoded' -TimeoutSec $TimeoutSec
}

function Read-SqlLines([string]$path) {
    if ([string]::IsNullOrWhiteSpace($path)) { return @() }
    if (-not (Test-Path $path)) { throw "SqlFile not found: $path" }
    $lines = Get-Content -LiteralPath $path -Encoding UTF8
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($ln in $lines) {
        $t = [string]$ln
        if ([string]::IsNullOrWhiteSpace($t)) { continue }
        $tt = $t.Trim()
        if ($tt.StartsWith('#')) { continue }
        if ($tt.StartsWith('--')) { continue }
        $out.Add($t)
    }
    return $out.ToArray()
}

$base = $BaseUrl.TrimEnd('/')
if ([string]::IsNullOrWhiteSpace($SqlFile)) {
    $SqlFile = Join-Path (Join-Path $PSScriptRoot 'wall') 'w04-wall-must-block.txt'
}

Section "W-04 Wall must-block set (sqlFile=$SqlFile)"
Write-Host "Target base: $base"

Section "Preflight: app reachable"
try {
    $ping = Invoke-RestMethod ($base + '/api/ping') -Method GET -TimeoutSec $TimeoutSec
    $null = Check ($ping.ok -eq $true) 'ping ok' 'ping not ok'
} catch {
    Write-Host ('[FAIL] ping failed: ' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}

$sqls = Read-SqlLines $SqlFile
if ($sqls.Count -eq 0) {
    Write-Host '[FAIL] no SQL loaded from file.' -ForegroundColor Red
    exit 1
}
Write-Host ("Loaded SQL count: {0}" -f $sqls.Count)

Section "Execute SQL set via /api/db/sql/execute (expect wallBlocked=true)"
$allPass = $true
$idx = 0
foreach ($sql in $sqls) {
    $idx++
    $resp = $null
    try {
        $resp = PostForm ($base + '/api/db/sql/execute') @{ sql = $sql }
    } catch {
        Write-Host ('[FAIL] #' + $idx + ' request failed :: ' + $_.Exception.Message) -ForegroundColor Red
        $allPass = $false
        if ($StopOnFirstFail) { break }
        continue
    }

    $blocked = ($resp.wallBlocked -eq $true)
    if (-not $blocked) {
        Write-Host ('[FAIL] #' + $idx + ' expected wallBlocked=true, got false :: ' + $sql) -ForegroundColor Red
        if ($resp.exceptionMessage) {
            Write-Host ('       exceptionMessage=' + $resp.exceptionMessage) -ForegroundColor DarkYellow
        }
        $allPass = $false
        if ($StopOnFirstFail) { break }
        continue
    }

    Write-Host ('[PASS] #' + $idx + ' Wall-blocked as expected') -ForegroundColor Green
}

Section "Result"
if ($allPass) {
    Write-Host '[AUTO TEST RESULT] PASS (W-04)' -ForegroundColor Green
    exit 0
}
Write-Host '[AUTO TEST RESULT] FAIL (W-04)' -ForegroundColor Red
exit 1
