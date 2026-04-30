param(
    [string]$BaseUrl = 'http://localhost:18080',
    [int]$IdleWaitSec = 12,
    [int]$TimeoutSec = 5
)

$ErrorActionPreference = 'Stop'

function Assert-True($cond, $msg) {
    if (-not $cond) { throw $msg }
}

$base = $BaseUrl.TrimEnd('/')

Write-Host "== P-02 Idle eviction / validate after idle ==" -ForegroundColor Cyan
Write-Host ("BaseUrl      : {0}" -f $base)
Write-Host ("IdleWaitSec  : {0}" -f $IdleWaitSec)
Write-Host ("TimeoutSec   : {0}" -f $TimeoutSec)

# Preflight
Invoke-RestMethod ($base + '/api/ping') -Method GET -TimeoutSec $TimeoutSec | Out-Null

Write-Host "Warmup: select1" -ForegroundColor DarkYellow
Invoke-RestMethod ($base + '/api/db/select1') -Method GET -TimeoutSec $TimeoutSec | Out-Null

Write-Host ("Sleeping {0}s to cross one eviction/idle-check cycle." -f $IdleWaitSec) -ForegroundColor DarkYellow
Start-Sleep -Seconds $IdleWaitSec

Write-Host "After idle: select1" -ForegroundColor DarkYellow
try {
    Invoke-RestMethod ($base + '/api/db/select1') -Method GET -TimeoutSec $TimeoutSec | Out-Null
} catch {
    throw ("[FAIL] select1 failed after idle wait: {0}" -f $_.Exception.Message)
}

Write-Host "[PASS] P-02 idle wait did not break connectivity." -ForegroundColor Green
exit 0

