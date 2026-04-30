param(
    [string]$BaseUrl = 'http://localhost:18080'
)

$ErrorActionPreference = 'Stop'

function Write-Section([string]$msg) {
    Write-Host ''
    Write-Host ('==== ' + $msg + ' ====') -ForegroundColor Cyan
}

function Assert-True($condition, [string]$passMsg, [string]$failMsg) {
    if ($condition) {
        Write-Host ('[PASS] ' + $passMsg) -ForegroundColor Green
        return $true
    }
    Write-Host ('[FAIL] ' + $failMsg) -ForegroundColor Red
    return $false
}

$allPass = $true
$base = $BaseUrl.TrimEnd('/')

Write-Section 'A-01/A-02 适配点检查（driver/dbType 推断）'
$infer = Invoke-RestMethod ($base + '/api/druid/infer') -Method GET
$driverVal = ($infer.PSObject.Properties | Where-Object { $_.Name -like '*getDriverClassName*' } | Select-Object -First 1).Value
$dbTypeVal = ($infer.PSObject.Properties | Where-Object { $_.Name -like '*getDbType*' } | Select-Object -First 1).Value

$ok = Assert-True ($driverVal -eq 'com.yashandb.jdbc.Driver') 'Driver 推断正确' 'Driver 推断不正确'
if (-not $ok) { $allPass = $false }
$ok = Assert-True ($dbTypeVal -eq 'oracle') 'DbType 推断正确' 'DbType 推断不正确'
if (-not $ok) { $allPass = $false }

Write-Section 'S-01..S-04 基础 CRUD 冒烟'
Invoke-RestMethod ($base + '/api/db/init') -Method POST | Out-Null

# insert
$body = @{ id = 201; name = 'auto_case' }
$insert = Invoke-RestMethod ($base + '/api/db/insert') -Method POST -Body $body -ContentType 'application/x-www-form-urlencoded'
$ok = Assert-True ($insert.rows -eq 1) 'insert 返回 rows=1' 'insert 未返回 rows=1'
if (-not $ok) { $allPass = $false }

# update
$body = @{ id = 201; name = 'auto_case_v2' }
$update = Invoke-RestMethod ($base + '/api/db/update') -Method PUT -Body $body -ContentType 'application/x-www-form-urlencoded'
$ok = Assert-True ($update.rows -eq 1) 'update 返回 rows=1' 'update 未返回 rows=1'
if (-not $ok) { $allPass = $false }

# list & verify
$list = Invoke-RestMethod ($base + '/api/db/list') -Method GET
$found = $false
foreach ($item in $list) {
    if ($item.id -eq 201 -and $item.name -eq 'auto_case_v2') { $found = $true; break }
}
$ok = Assert-True $found 'list 能查询到更新后的目标数据' 'list 未查询到目标数据'
if (-not $ok) { $allPass = $false }

# delete
$del = Invoke-RestMethod ($base + '/api/db/delete?id=201') -Method DELETE
$ok = Assert-True ($del.rows -eq 1) 'delete 返回 rows=1' 'delete 未返回 rows=1'
if (-not $ok) { $allPass = $false }

Write-Section 'T-01 事务回滚验证 insertRollback'
$txnId = 202
$txnName = 'auto_txn_rollback'
$txnResp = Invoke-RestMethod ($base + '/api/db/txn/insertRollback') -Method POST -Body @{ id = $txnId; name = $txnName } -ContentType 'application/x-www-form-urlencoded'
$ok = Assert-True ($txnResp.inserted -eq $true) '事务 insert 成功' '事务 insert 未成功'
if (-not $ok) { $allPass = $false }
$ok = Assert-True ($txnResp.existsAfterRollback -eq $false) 'rollback 后记录不可见' 'rollback 后记录仍可见'
if (-not $ok) { $allPass = $false }

Write-Section 'W-02 Wall 全自动断言（DROP TABLE 必须被拦截）'
# allowed: select 语句在仅禁止 DROP TABLE 的前提下应允许通过
$allowedSql = 'SELECT 1 FROM dual'
$allowedResp = Invoke-RestMethod ($base + '/api/db/sql/execute') -Method POST -Body @{ sql = $allowedSql } -ContentType 'application/x-www-form-urlencoded'
$ok = Assert-True ($allowedResp.success -eq $true) 'allowed SQL 执行成功' 'allowed SQL 执行失败'
if (-not $ok) { $allPass = $false }
$ok = Assert-True ($allowedResp.wallBlocked -eq $false) 'allowed SQL 不应被 Wall 拦截' 'allowed SQL 被错误拦截'
if (-not $ok) { $allPass = $false }

# blocked: drop table 应被 Wall 拦截（不应落到 DB 执行）
$blockedSql = 'DROP TABLE DRUID_COMPAT_TEST_WALL_DROP_NOT_EXIST'
$blockedResp = Invoke-RestMethod ($base + '/api/db/sql/execute') -Method POST -Body @{ sql = $blockedSql } -ContentType 'application/x-www-form-urlencoded'
$ok = Assert-True ($blockedResp.success -eq $false) 'blocked SQL 不应成功执行' 'blocked SQL 异常地成功执行'
if (-not $ok) { $allPass = $false }
$ok = Assert-True ($blockedResp.wallBlocked -eq $true) 'blocked SQL 必须被 Wall 拦截' 'blocked SQL 未被 Wall 拦截（需确认 Wall 配置生效）'
if (-not $ok) { $allPass = $false }

Write-Section 'E-01 异常路径（非法 SQL 不应触发 Wall）'
$invalidSql = 'SELECT * FROM DRUID_COMPAT_TEST_NOT_EXIST_ABCXYZ'
$invalidResp = Invoke-RestMethod ($base + '/api/db/sql/execute') -Method POST -Body @{ sql = $invalidSql } -ContentType 'application/x-www-form-urlencoded'
$ok = Assert-True ($invalidResp.success -eq $false) '非法 SQL 执行失败' '非法 SQL 意外成功'
if (-not $ok) { $allPass = $false }
$ok = Assert-True ($invalidResp.wallBlocked -eq $false) '非法 SQL 不应被 Wall 拦截' '非法 SQL 被 Wall 拦截（可能需要调整 Wall 规则/断言）'
if (-not $ok) { $allPass = $false }

Write-Section 'M-01 监控数据可见性（页面可达）'
# 生成一些 SQL 访问流量
for ($i = 0; $i -lt 20; $i++) {
    Invoke-RestMethod ($base + '/api/db/select1') -Method GET | Out-Null
}

try {
    $page = Invoke-WebRequest ($base + '/druid/index.html') -UseBasicParsing -Method GET
    $pageOk = ($page.StatusCode -ge 200 -and $page.StatusCode -lt 500)
} catch {
    $pageOk = $false
}

try {
    # 用 JSON 接口来判定：至少应有聚合内容
    $sqlJsonResp = Invoke-WebRequest ($base + '/druid/sql.json') -UseBasicParsing -Method GET
    $sqlJsonText = $sqlJsonResp.Content
    $sqlOk = ($sqlJsonResp.StatusCode -eq 200 -and ($sqlJsonText -match '(?i)select\s+1\s+from\s+dual' -or $sqlJsonText -match 'DRUID_COMPAT_TEST'))
} catch {
    $sqlOk = $false
}

try {
    $uriJsonResp = Invoke-WebRequest ($base + '/druid/weburi.json') -UseBasicParsing -Method GET
    $uriText = $uriJsonResp.Content
    $uriOk = ($uriJsonResp.StatusCode -eq 200 -and ($uriText -match '/api/db/select1' -or $uriText -match '/api/db/list'))
} catch {
    $uriOk = $false
}

$ok = Assert-True ($pageOk -and $sqlOk -and $uriOk) 'Druid 监控：页面可达且 SQL/URI 有聚合数据' 'Druid 监控：聚合数据缺失或接口不可用'
if (-not $ok) { $allPass = $false }

Write-Section '自动化结果汇总'
if ($allPass) {
    Write-Host 'AUTO TEST RESULT: PASS' -ForegroundColor Green
    exit 0
}

Write-Host 'AUTO TEST RESULT: FAIL' -ForegroundColor Red
exit 1

