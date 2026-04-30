param(
    [string]$BaseUrl = 'http://localhost:18080',
    [int]$TimeoutSec = 10
)

$ErrorActionPreference = 'Stop'

function Section([string]$msg) {
    Write-Host ''
    Write-Host ('==== ' + $msg + ' ====') -ForegroundColor Cyan
}

$base = $BaseUrl.TrimEnd('/')
$w03 = Join-Path $PSScriptRoot 'run-auto-tests-w03-wall-false-positive.ps1'
$w04 = Join-Path $PSScriptRoot 'run-auto-tests-w04-wall-must-block.ps1'

Section 'Wall regression: W-03 (multi-file) + W-04'
$p1 = Start-Process -FilePath 'powershell.exe' -ArgumentList @(
    '-NoProfile',
    '-ExecutionPolicy', 'Bypass',
    '-File', $w03,
    '-BaseUrl', $base,
    '-TimeoutSec', ([string]$TimeoutSec)
) -Wait -PassThru -NoNewWindow

if ($p1.ExitCode -ne 0) {
    Write-Host '[FAIL] W-03 failed.' -ForegroundColor Red
    exit $p1.ExitCode
}

$p2 = Start-Process -FilePath 'powershell.exe' -ArgumentList @(
    '-NoProfile',
    '-ExecutionPolicy', 'Bypass',
    '-File', $w04,
    '-BaseUrl', $base,
    '-TimeoutSec', ([string]$TimeoutSec)
) -Wait -PassThru -NoNewWindow

if ($p2.ExitCode -ne 0) {
    Write-Host '[FAIL] W-04 failed.' -ForegroundColor Red
    exit $p2.ExitCode
}

Write-Host '[AUTO TEST RESULT] PASS (Wall regression W-03+W-04)' -ForegroundColor Green
exit 0
