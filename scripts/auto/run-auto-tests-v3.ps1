param(
    [string]$BaseUrl = 'http://localhost:18080'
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
    return Invoke-RestMethod $url -Method POST -Body $body -ContentType 'application/x-www-form-urlencoded'
}

function Get-ResponseText($resp) {
    if ($null -eq $resp) { return '' }
    $c = $resp.Content
    if ($c -is [byte[]]) {
        return [System.Text.Encoding]::UTF8.GetString($c)
    }
    return [string]$c
}

$allPass = $true
$base = $BaseUrl.TrimEnd('/')

Section 'A-01 Driver/DbType inference'
$infer = Invoke-RestMethod ($base + '/api/druid/infer') -Method GET
$driverVal = ($infer.PSObject.Properties | Where-Object { $_.Name -like '*getDriverClassName*' } | Select-Object -First 1).Value
$dbTypeVal = ($infer.PSObject.Properties | Where-Object { $_.Name -like '*getDbType*' } | Select-Object -First 1).Value
$allPass = (Check ($driverVal -eq 'com.yashandb.jdbc.Driver') 'Driver inferred OK' 'Driver inferred NOT OK') -and $allPass
$allPass = (Check ($dbTypeVal -eq 'oracle') 'DbType inferred OK' 'DbType inferred NOT OK') -and $allPass

Section 'S-01..S-04 CRUD smoke'
Invoke-RestMethod ($base + '/api/db/init') -Method POST | Out-Null

$id = 301
$name1 = 'auto_case_v3_1'
$name2 = 'auto_case_v3_2'

$insert = PostForm ($base + '/api/db/insert') @{ id = $id; name = $name1 }
$allPass = (Check ($insert.rows -eq 1) 'insert rows=1' 'insert rows != 1') -and $allPass

$update = Invoke-RestMethod ($base + '/api/db/update') -Method PUT -Body @{ id = $id; name = $name2 } -ContentType 'application/x-www-form-urlencoded'
$allPass = (Check ($update.rows -eq 1) 'update rows=1' 'update rows != 1') -and $allPass

$list = Invoke-RestMethod ($base + '/api/db/list') -Method GET
$found = $false
foreach ($item in $list) {
    if ($item.id -eq $id -and $item.name -eq $name2) { $found = $true; break }
}
$allPass = (Check $found 'list contains updated row' 'list missing updated row') -and $allPass

$del = Invoke-RestMethod ($base + '/api/db/delete?id=' + $id) -Method DELETE
$allPass = (Check ($del.rows -eq 1) 'delete rows=1' 'delete rows != 1') -and $allPass

Section 'T-01 txn insert + rollback'
$txnId = 302
$txnName = 'auto_txn_rollback_v3'
$txnResp = PostForm ($base + '/api/db/txn/insertRollback') @{ id = $txnId; name = $txnName }
$allPass = (Check ($txnResp.inserted -eq $true) 'txn inserted' 'txn insert failed') -and $allPass
$allPass = (Check ($txnResp.existsAfterRollback -eq $false) 'rollback verified (not exists)' 'rollback verification failed') -and $allPass

Section 'W-02 Wall automated: allow SELECT, block DROP TABLE'
$allowedSql = 'SELECT 1 FROM dual'
$allowedResp = PostForm ($base + '/api/db/sql/execute') @{ sql = $allowedSql }
$allPass = (Check ($allowedResp.success -eq $true) 'Wall allow: success' 'Wall allow: failed') -and $allPass
$allPass = (Check ($allowedResp.wallBlocked -eq $false) 'Wall allow: not blocked' 'Wall allow: unexpectedly blocked') -and $allPass

$blockedSql = 'DROP TABLE DRUID_COMPAT_TEST_WALL_DROP_NOT_EXIST'
$blockedResp = PostForm ($base + '/api/db/sql/execute') @{ sql = $blockedSql }
$allPass = (Check ($blockedResp.success -eq $false) 'Wall block: not success' 'Wall block: unexpectedly success') -and $allPass
$allPass = (Check ($blockedResp.wallBlocked -eq $true) 'Wall block: wallBlocked=true' 'Wall block: wallBlocked=false (config not applied?)') -and $allPass

Section 'E-01 Exception path: invalid SQL should not be Wall-blocked'
$invalidSql = 'SELECT * FROM DRUID_COMPAT_TEST_NOT_EXIST_ABCXYZ'
$invalidResp = PostForm ($base + '/api/db/sql/execute') @{ sql = $invalidSql }
$allPass = (Check ($invalidResp.success -eq $false) 'invalid SQL fails' 'invalid SQL unexpectedly succeeded') -and $allPass
$allPass = (Check ($invalidResp.wallBlocked -eq $false) 'invalid SQL: not Wall-blocked' 'invalid SQL: unexpectedly Wall-blocked') -and $allPass

Section 'M-01 Stat monitoring: page reachable and JSON has aggregation'
try {
    $page = Invoke-WebRequest ($base + '/druid/index.html') -UseBasicParsing -Method GET
    $pageOk = ($page.StatusCode -ge 200 -and $page.StatusCode -lt 500)
} catch {
    $pageOk = $false
}

try {
    # Druid UI uses POST for JSON APIs
    $sqlJsonResp = Invoke-WebRequest ($base + '/druid/sql.json') -UseBasicParsing -Method POST
    $sqlText = Get-ResponseText $sqlJsonResp
    $sqlObj = $sqlText | ConvertFrom-Json
    $sqlOk = ($sqlJsonResp.StatusCode -eq 200 `
        -and $sqlObj.ResultCode -eq 1 `
        -and $null -ne $sqlObj.Content `
        -and $sqlObj.Content.Count -gt 0)
} catch {
    $sqlOk = $false
}

try {
    $uriJsonResp = Invoke-WebRequest ($base + '/druid/weburi.json') -UseBasicParsing -Method POST
    $uriText = Get-ResponseText $uriJsonResp
    $uriObj = $uriText | ConvertFrom-Json
    $uriOk = ($uriJsonResp.StatusCode -eq 200 `
        -and $uriObj.ResultCode -eq 1 `
        -and $null -ne $uriObj.Content `
        -and $uriObj.Content.Count -gt 0)
} catch {
    $uriOk = $false
}

$allPass = (Check ($pageOk -and $sqlOk -and $uriOk) 'Druid monitoring page+JSON OK' 'Druid monitoring JSON empty/missing') -and $allPass

Section 'Result'
if ($allPass) {
    Write-Host '[AUTO TEST RESULT] PASS' -ForegroundColor Green
    exit 0
}
Write-Host '[AUTO TEST RESULT] FAIL' -ForegroundColor Red
exit 1

