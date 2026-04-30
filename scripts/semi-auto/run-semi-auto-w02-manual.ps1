param(
    [string]$BaseUrl = "http://localhost:18080"
)

$ErrorActionPreference = "Stop"

Write-Host "准备半自动 Wall 取证环境（基于 /api/db/sql/execute）..." -ForegroundColor Cyan

# 1) 确保测试表存在（不影响 Wall 黑名单取证）
Invoke-RestMethod "$BaseUrl/api/db/init" -Method POST | Out-Null

# 2) 触发一次“确定会被 Wall 拦截”的 SQL（DROP TABLE）
# 依赖配置：spring.datasource.druid.filter.wall.enabled=true
#      以及：spring.datasource.druid.filter.wall.config.drop-table-allow=false
$blockedSql = "DROP TABLE DRUID_COMPAT_TEST_WALL_DROP_NOT_EXIST"
$resp = Invoke-RestMethod "$BaseUrl/api/db/sql/execute" -Method POST `
    -Body @{ sql = $blockedSql } `
    -ContentType "application/x-www-form-urlencoded"

Write-Host ""
Write-Host "触发结果（用于自动/半自动判定）：" -ForegroundColor Cyan
$resp | ConvertTo-Json -Depth 6 | Write-Host

if ($resp.wallBlocked -eq $true) {
    Write-Host "[PASS] Wall 拦截已触发（wallBlocked=true）。接下来请去 UI 截图取证。" -ForegroundColor Green
} else {
    Write-Host "[FAIL] wallBlocked=false。请先检查 Wall 配置是否生效，然后再重试。" -ForegroundColor Red
}

Write-Host ""
Write-Host "请按以下步骤人工完成 W-02（Wall 拦截）UI 取证：" -ForegroundColor Yellow
Write-Host "1) 打开 Wall 控制台：$BaseUrl/druid/wall.html"
Write-Host "2) 滚动到页面下方的「SQL防护统计 - 黑名单」表格。"
Write-Host "3) 使用 Ctrl+F 搜索：DRUID_COMPAT_TEST_WALL_DROP_NOT_EXIST 或 DROP TABLE"
Write-Host "4) 截图保存到 reports/（建议命名：W02_wall_blacklist.png），要求截图中包含：SQL + violationMessage（应包含 drop table not allow）。"
Write-Host "5) 可选：打开 JSON API 验证：$BaseUrl/druid/wall.json 并搜索同样关键字，再保存一张截图（W02_wall_json.png）。"

Write-Host ""
Write-Host "说明：本流程不再依赖“字符串拼接注入”，而是用 DROP TABLE 规则做确定性拦截，便于稳定取证。" -ForegroundColor DarkYellow
