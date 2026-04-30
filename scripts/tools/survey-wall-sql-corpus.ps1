param(
    [string]$BaseUrl = 'http://localhost:18080',
    [string]$SqlFile = '',
    [string]$OutCsv = '',
    [int]$TimeoutSec = 30,
    [int]$MaxLines = 0,
    [switch]$FailIfSelectLikeWallBlocked
)

$ErrorActionPreference = 'Stop'

function PostForm($url, $body) {
    return Invoke-RestMethod $url -Method POST -Body $body -ContentType 'application/x-www-form-urlencoded' -TimeoutSec $TimeoutSec
}

function Escape-CsvField([string]$s) {
    if ($null -eq $s) { return '""' }
    $t = $s -replace '"', '""'
    return '"' + $t + '"'
}

function Is-SelectLike([string]$sql) {
    if ([string]::IsNullOrWhiteSpace($sql)) { return $false }
    $t = $sql.TrimStart()
    # Treat as "read query" only when it is clearly a query:
    # - SELECT ...
    # - VALUES ...
    # - WITH <cte_name>(...) AS ( ... ) SELECT ...
    if ($t -match '^(?i)SELECT\b') {
        # Exclude explain plan output tables accidentally captured as SQL
        if ($t -match '^(?i)SELECT\s+STATEMENT\s*\|') { return $false }
        return $true
    }
    if ($t -match '^(?i)VALUES\b') { return $true }
    if ($t -match '^(?is)WITH\s+[A-Z0-9_]+\s*(\([^)]*\))?\s+AS\s*\(') { return $true }
    return $false
}

function Normalize-Sql([string]$sql) {
    if ([string]::IsNullOrWhiteSpace($sql)) { return '' }
    $t = $sql.Trim()
    # 执行端与部分示例不接受尾部分号；Wall 也会将多语句视为高风险
    while ($t.EndsWith(';')) { $t = $t.Substring(0, $t.Length - 1).TrimEnd() }
    $t = ($t -replace '\s{2,}', ' ').Trim()
    return $t
}

if ([string]::IsNullOrWhiteSpace($SqlFile)) {
    $repoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $SqlFile = Join-Path $repoRoot 'scripts\auto\wall\generated\manual-sql-corpus.txt'
}

if (-not (Test-Path -LiteralPath $SqlFile)) {
    Write-Host "[FAIL] SQL 语料文件不存在: $SqlFile" -ForegroundColor Red
    Write-Host "      请先运行: scripts/tools/extract-yashan-manual-sql.ps1" -ForegroundColor Yellow
    exit 1
}

if ([string]::IsNullOrWhiteSpace($OutCsv)) {
    $repoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $genDir = Join-Path $repoRoot 'scripts\auto\wall\generated'
    if (-not (Test-Path -LiteralPath $genDir)) {
        New-Item -ItemType Directory -Path $genDir -Force | Out-Null
    }
    $OutCsv = Join-Path $genDir ('wall-survey-{0:yyyyMMdd-HHmmss}.csv' -f (Get-Date))
}

$base = $BaseUrl.TrimEnd('/')
$lines = Get-Content -LiteralPath $SqlFile -Encoding UTF8

$executed = 0
$wallBlocked = 0
$wallBlockedSelectLike = 0
$success = 0
$rows = New-Object System.Collections.Generic.List[string]

$rows.Add('lineIndex,selectLike,wallBlocked,success,exceptionClass,sqlPrefix,exceptionMessage')

$idx = 0
foreach ($ln in $lines) {
    $idx++
    if ($MaxLines -gt 0 -and $executed -ge $MaxLines) { break }

    $t = [string]$ln
    if ([string]::IsNullOrWhiteSpace($t)) { continue }
    $tt = $t.Trim()
    if ($tt.StartsWith('#')) { continue }
    if ($tt.StartsWith('--')) { continue }

    $sql = Normalize-Sql $t
    if ([string]::IsNullOrWhiteSpace($sql)) { continue }

    $executed++
    $sel = Is-SelectLike $sql
    $resp = $null
    $ok = $false
    $blocked = $false
    $exClass = ''
    $exMsg = ''
    try {
        $resp = PostForm ($base + '/api/db/sql/execute') @{ sql = $sql }
        $blocked = ($resp.wallBlocked -eq $true)
        $ok = ($resp.success -eq $true)
        $exClass = [string]$resp.exceptionClass
        $exMsg = [string]$resp.exceptionMessage
    } catch {
        $exClass = 'HTTP_ERROR'
        $exMsg = $_.Exception.Message
    }

    if ($blocked) { $wallBlocked++ }
    if ($blocked -and $sel) { $wallBlockedSelectLike++ }
    if ($ok) { $success++ }

    $prefix = $sql
    if ($prefix.Length -gt 400) { $prefix = $prefix.Substring(0, 400) }
    if ($exMsg.Length -gt 500) { $exMsg = $exMsg.Substring(0, 500) }

    $rows.Add((
            '{0},{1},{2},{3},{4},{5},{6}' -f $idx,
            ($(if ($sel) { 1 } else { 0 })),
            ($(if ($blocked) { 1 } else { 0 })),
            ($(if ($ok) { 1 } else { 0 })),
            (Escape-CsvField $exClass),
            (Escape-CsvField $prefix),
            (Escape-CsvField $exMsg)
        ))
}

$utf8NoBom = New-Object System.Text.UTF8Encoding $false
[System.IO.File]::WriteAllLines($OutCsv, $rows, $utf8NoBom)

Write-Host ''
Write-Host '==== Wall SQL corpus survey (informational) ====' -ForegroundColor Cyan
Write-Host ("SQL lines executed: {0}" -f $executed)
Write-Host ("wallBlocked=true        : {0}" -f $wallBlocked)
Write-Host ("wallBlocked & SELECT-like: {0}" -f $wallBlockedSelectLike)
Write-Host ("success=true            : {0}" -f $success)
Write-Host ("CSV report: {0}" -f $OutCsv) -ForegroundColor Cyan
Write-Host ''
Write-Host 'NOTE: This script is an informational survey (manual corpus x Druid Wall).' -ForegroundColor DarkYellow
Write-Host '      Execution failure (YashanDB error) is NOT treated as a test failure.' -ForegroundColor DarkYellow
Write-Host '      If SELECT/CTE-like statements are wallBlocked, review them first (possible false positive or truncated snippet).' -ForegroundColor DarkYellow

if ($FailIfSelectLikeWallBlocked -and $wallBlockedSelectLike -gt 0) {
    Write-Host ("[FAIL] -FailIfSelectLikeWallBlocked: SELECT-like blocked count = {0}" -f $wallBlockedSelectLike) -ForegroundColor Red
    exit 1
}

Write-Host '[SURVEY DONE] exit 0' -ForegroundColor Green
exit 0
