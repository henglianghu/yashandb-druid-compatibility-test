param(
    [string]$BaseUrl = 'http://localhost:18080',
    [string]$SqlFile = '',
    [string[]]$SqlFiles = @(),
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
$wallDir = Join-Path $PSScriptRoot 'wall'

$fileList = @()
if (-not [string]::IsNullOrWhiteSpace($SqlFile)) {
    $fileList = @($SqlFile)
} elseif ($null -ne $SqlFiles -and $SqlFiles.Count -gt 0) {
    $fileList = $SqlFiles
} else {
    $fileList = @(
        (Join-Path $wallDir 'w03-legal-sql.txt'),
        (Join-Path $wallDir 'w03-yashan-syntax.txt')
    )
}

Section "W-03 Wall false-positive set (files=$($fileList.Count))"
Write-Host "Target base: $base"
foreach ($f in $fileList) {
    Write-Host "  SQL file: $f"
}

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

$allPass = $true
$globalIdx = 0

foreach ($sqlPath in $fileList) {
    Section "File: $sqlPath"
    $sqls = Read-SqlLines $sqlPath
    if ($sqls.Count -eq 0) {
        Write-Host '[FAIL] no SQL loaded from file.' -ForegroundColor Red
        $allPass = $false
        if ($StopOnFirstFail) { break }
        continue
    }
    Write-Host ("Loaded SQL count: {0}" -f $sqls.Count)

    foreach ($sql in $sqls) {
        $globalIdx++
        $resp = $null
        try {
            $resp = PostForm ($base + '/api/db/sql/execute') @{ sql = $sql }
        } catch {
            Write-Host ('[FAIL] #' + $globalIdx + ' request failed :: ' + $_.Exception.Message) -ForegroundColor Red
            $allPass = $false
            if ($StopOnFirstFail) { break }
            continue
        }

        $blocked = ($resp.wallBlocked -eq $true)
        if ($blocked) {
            Write-Host ('[FAIL] #' + $globalIdx + ' wallBlocked=true :: ' + $sql) -ForegroundColor Red
            if ($resp.exceptionMessage) {
                Write-Host ('       exceptionMessage=' + $resp.exceptionMessage) -ForegroundColor DarkYellow
            }
            $allPass = $false
            if ($StopOnFirstFail) { break }
            continue
        }

        Write-Host ('[PASS] #' + $globalIdx + ' not Wall-blocked') -ForegroundColor Green
    }

    if ($StopOnFirstFail -and -not $allPass) { break }
}

Section "Result"
if ($allPass) {
    Write-Host '[AUTO TEST RESULT] PASS (W-03)' -ForegroundColor Green
    exit 0
}
Write-Host '[AUTO TEST RESULT] FAIL (W-03)' -ForegroundColor Red
exit 1
