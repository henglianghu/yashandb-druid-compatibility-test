param(
    [string]$ManualRoot = '',
    [string]$OutFile = '',
    [int]$MaxBlocks = 100000,
    [int]$MaxSqlChars = 12000,
    [int]$MinSqlChars = 3,
    [switch]$SelfCheck
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($ManualRoot)) {
    $ManualRoot = [string]$env:YASHANDB_SQL_MANUAL_ROOT
}

if ([string]::IsNullOrWhiteSpace($ManualRoot)) {
    Write-Host '[FAIL] Manual root not provided.' -ForegroundColor Red
    Write-Host '  Provide -ManualRoot or set env var YASHANDB_SQL_MANUAL_ROOT.' -ForegroundColor Yellow
    exit 1
}

if (-not (Test-Path -LiteralPath $ManualRoot)) {
    Write-Host ("[FAIL] Manual root not found: {0}" -f $ManualRoot) -ForegroundColor Red
    exit 1
}

if ([string]::IsNullOrWhiteSpace($OutFile)) {
    $repoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $genDir = Join-Path $repoRoot 'scripts\auto\wall\generated'
    if (-not (Test-Path -LiteralPath $genDir)) {
        New-Item -ItemType Directory -Path $genDir -Force | Out-Null
    }
    $OutFile = Join-Path $genDir 'manual-sql-corpus.txt'
}

# Extract markdown fenced blocks: ```sql / ```plsql
$rx = [regex]::new('(?is)```\s*(?:sql|plsql)\s*\r?\n(.*?)```', [System.Text.RegularExpressions.RegexOptions]::Compiled)

$files = Get-ChildItem -LiteralPath $ManualRoot -Recurse -File -Filter '*.md' | Sort-Object FullName

$seen = New-Object 'System.Collections.Generic.HashSet[string]'
$outList = New-Object System.Collections.Generic.List[string]

function LooksLikeSqlLine([string]$line) {
    if ([string]::IsNullOrWhiteSpace($line)) { return $false }
    $t = $line.TrimStart()
    # strip common client prompts (yasql / sqlplus-like)
    $t = ($t -replace '^(?i)(sql>|yasql>|yashan>|plsql>)\s*', '')
    $t = $t.TrimStart()
    if ($t.StartsWith('--') -or $t.StartsWith('#')) { return $false }
    # filter common output / hints
    if ($t -match '^(?i)(rows fetched\\.|pl/sql succeed\\.|succeed\\.|error\\b|\\[[0-9]+:[0-9]+\\]yas-|yas-[0-9]{5})') { return $false }
    if ($t -match '^-{3,}$') { return $false }
    # common table outputs (keep this list narrow to avoid filtering real SQL)
    if ($t -match '^(?i)(name\\s+value|area_no\\s+area_name|year\\s+product|key_id\\s+tag)\\b') { return $false }
    return $true
}

function NormalizeAndSplitStatements([string]$rawBlock) {
    # Robust mode: treat each fenced block as mixed content (SQL + output).
    # Strategy:
    # - remove prompts and comments
    # - then extract *substrings* that look like statements starting with a keyword,
    #   ending at ';' or end-of-block (non-greedy).

    $tmp = $rawBlock
    # strip common client prompts
    $tmp = $tmp -replace '(?im)^\s*(sql>|yasql>|yashan>|plsql>)\s*', ''
    # drop line comments
    $tmp = $tmp -replace '(?m)^\s*--.*$', ''
    $tmp = $tmp -replace '(?m)^\s*#.*$', ''
    # drop block comments
    $tmp = $tmp -replace '(?s)/\*.*?\*/', ' '

    # normalize whitespace for easier parsing
    $norm = $tmp -replace "(`r`n|`n|`r)", ' '
    $norm = ($norm -replace '\s{2,}', ' ').Trim()
    if ([string]::IsNullOrWhiteSpace($norm)) { return @() }

    $stmtRx = [regex]::new('(?is)\b(WITH|SELECT|INSERT|UPDATE|DELETE|MERGE|CREATE|ALTER|DROP|TRUNCATE|GRANT|REVOKE|COMMENT|BEGIN|DECLARE|CALL|EXPLAIN|SHOW)\b.*?(?:;|$)')
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($m in $stmtRx.Matches($norm)) {
        $s2 = [string]$m.Value
        if ([string]::IsNullOrWhiteSpace($s2)) { continue }
        $s2 = $s2.Trim()
        while ($s2.EndsWith(';')) { $s2 = $s2.Substring(0, $s2.Length - 1).TrimEnd() }
        while ($s2.StartsWith('(')) { $s2 = $s2.Substring(1).TrimStart() }
        $s2 = ($s2 -replace '\s{2,}', ' ').Trim()
        if ($s2.Length -lt $MinSqlChars) { continue }
        # Drop orphan fragments like "WITH BACKUP" (often tail of other statements).
        if ($s2 -match '^(?i)WITH\s+\w+\s*$' -and $s2 -notmatch '^(?i)WITH\s+\w+\s*\(?.*?\)\s*AS\s*\(') { continue }
        if ($s2 -match '^(?i)WITH\s+BACKUP\s*$') { continue }
        # Drop EXPLAIN PLAN output tables accidentally captured as "SELECT ..."
        # Typical pattern: "SELECT STATEMENT | ... | TABLE ACCESS ..."
        if ($s2 -match '^(?i)SELECT\s+STATEMENT\s*\|') { continue }
        if ($s2 -match '\b(TABLE ACCESS|NESTED LOOPS|HASH JOIN|PX\s|VIEW\s*\|)\b' -and $s2.Contains('|')) { continue }
        if ($s2.Length -gt $MaxSqlChars) { $s2 = $s2.Substring(0, $MaxSqlChars) }
        $out.Add($s2)
    }
    return $out.ToArray()
}

$matchedBlocks = 0
$blocksWithStatements = 0
$samplePrinted = $false

foreach ($f in $files) {
    if ($outList.Count -ge $MaxBlocks) { break }
    $text = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8)
    foreach ($m in $rx.Matches($text)) {
        if ($outList.Count -ge $MaxBlocks) { break }
        $matchedBlocks++
        $raw = $m.Groups[1].Value.Trim()
        if ($raw.Length -lt $MinSqlChars) { continue }

        $stmts = NormalizeAndSplitStatements $raw
        if ($stmts.Count -gt 0) { $blocksWithStatements++ }
        if ($SelfCheck -and -not $samplePrinted) {
            if ($stmts.Count -gt 0) {
                Write-Host ("[SELFCHECK] first statement sample: {0}" -f $stmts[0]) -ForegroundColor DarkYellow
                $samplePrinted = $true
            }
        }
        foreach ($s in $stmts) {
            if ($outList.Count -ge $MaxBlocks) { break }
            $key = $s.ToLowerInvariant()
            if ($seen.Contains($key)) { continue }
            $null = $seen.Add($key)
            $outList.Add($s)
        }
    }
}

$utf8NoBom = New-Object System.Text.UTF8Encoding $false
[System.IO.File]::WriteAllLines($OutFile, $outList, $utf8NoBom)

Write-Host ("[OK] md files: {0}, unique statements: {1}" -f $files.Count, $outList.Count) -ForegroundColor Green
Write-Host ("     output: {0}" -f $OutFile) -ForegroundColor Cyan
if ($SelfCheck) {
    Write-Host ("[SELFCHECK] matched fenced blocks: {0}, blocks produced statements: {1}" -f $matchedBlocks, $blocksWithStatements) -ForegroundColor DarkYellow
}
