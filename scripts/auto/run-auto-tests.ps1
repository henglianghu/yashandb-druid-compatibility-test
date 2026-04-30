param(
    [string]$BaseUrl = "http://localhost:18080"
)

$ErrorActionPreference = "Stop"

function Write-Section($msg) {
    Write-Host ""
    Write-Host "==== $msg ====" -ForegroundColor Cyan
}

function Assert-True($condition, $passMsg, $failMsg) {
    if ($condition) {
        Write-Host "[PASS] $passMsg" -ForegroundColor Green
        return $true
    }
    Write-Host "[FAIL] $failMsg" -ForegroundColor Red
    return $false
}

$allPass = $true

Write-Section "A-01/A-02 适配点检查（driver/dbType 推断）"
$infer = Invoke-RestMethod "$BaseUrl/api/druid/infer" -Method GET
$driverProp = $infer.PSObject.Properties | Where-Object { $_.Name -like "*getDriverClassName*" } | Select-Object -First 1
$dbTypeProp = $infer.PSObject.Properties | Where-Object { $_.Name -like "*getDbType*" } | Select-Object -First 1
$driverVal = if ($driverProp) { $driverProp.Value } else { $null }
$dbTypeVal = if ($dbTypeProp) { $dbTypeProp.Value } else { $null }

$ok = Assert-True ($driverVal -eq "com.yashandb.jdbc.Driver") "Driver 推断正确" "Driver 推断不正确"
if (-not $ok) { $allPass = $false }

$ok = Assert-True ($dbTypeVal -eq "oracle") "DbType 推断正确" "DbType 推断不正确"
if (-not $ok) { $allPass = $false }

Write-Section "S-01..S-04 基础 CRUD 冒烟"
Invoke-RestMethod "$BaseUrl/api/db/init" -Method POST | Out-Null
$insert = Invoke-RestMethod "$BaseUrl/api/db/insert?id=201&name=auto_case" -Method POST
$ok = Assert-True ($insert.rows -eq 1) "insert 返回 rows=1" "insert 未返回 rows=1"
if (-not $ok) { $allPass = $false }

$update = Invoke-RestMethod "$BaseUrl/api/db/update?id=201&name=auto_case_v2" -Method PUT
$ok = Assert-True ($update.rows -eq 1) "update 返回 rows=1" "update 未返回 rows=1"
if (-not $ok) { $allPass = $false }

$list = Invoke-RestMethod "$BaseUrl/api/db/list" -Method GET
$found = $false
foreach ($item in $list) {
    if ($item.id -eq 201 -and $item.name -eq "auto_case_v2") {
        $found = $true
        break
    }
}
$ok = Assert-True $found "list 能查询到更新后的目标数据" "list 未查询到目标数据"
if (-not $ok) { $allPass = $false }

$delete = Invoke-RestMethod "$BaseUrl/api/db/delete?id=201" -Method DELETE
$ok = Assert-True ($delete.rows -eq 1) "delete 返回 rows=1" "delete 未返回 rows=1"
if (-not $ok) { $allPass = $false }

Write-Section "W-02 注入防护（参数化路径）"
$rawInjectionPayload = "' OR '1'='1 --"
$body = @{
    id = 202
    name = $rawInjectionPayload
}
Invoke-RestMethod "$BaseUrl/api/db/insert" -Method POST -Body $body -ContentType "application/x-www-form-urlencoded; charset=UTF-8" | Out-Null
$afterInject = Invoke-RestMethod "$BaseUrl/api/db/list" -Method GET
$injectFound = $false
foreach ($item in $afterInject) {
    if ($item.id -eq 202) {
        $injectFound = $true
        break
    }
}
$ok = Assert-True $injectFound "注入样例作为普通参数写入（未导致 SQL 结构被篡改）" "注入样例行为异常，请检查"
if (-not $ok) { $allPass = $false }
Invoke-RestMethod "$BaseUrl/api/db/delete?id=202" -Method DELETE | Out-Null

Write-Section "M-01 监控数据可见性（接口级自动判定）"
for ($i = 0; $i -lt 25; $i++) {
    Invoke-RestMethod "$BaseUrl/api/db/select1" -Method GET | Out-Null
}

$monitorOk = $false
$monitorEndpoints = @(
    "$BaseUrl/druid/sql.json",
    "$BaseUrl/druid/weburi.json"
)

foreach ($url in $monitorEndpoints) {
    try {
        $resp = Invoke-WebRequest $url -UseBasicParsing
        if ($resp.StatusCode -eq 200 -and $resp.Content.Length -gt 0) {
            $monitorOk = $true
            break
        }
    } catch {
        # Ignore and continue next endpoint
    }
}

$ok = Assert-True $monitorOk "Druid 监控接口可访问且有返回内容" "Druid 监控接口不可用或无返回内容"
if (-not $ok) { $allPass = $false }

Write-Section "自动化结果汇总"
if ($allPass) {
    Write-Host "AUTO TEST RESULT: PASS" -ForegroundColor Green
    exit 0
}

Write-Host "AUTO TEST RESULT: FAIL" -ForegroundColor Red
exit 1
