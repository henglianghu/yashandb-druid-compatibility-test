param(
    [string]$BaseUrl = "http://localhost:18080"
)

$ErrorActionPreference = "Stop"

Write-Host "步骤1：先执行一轮流量，生成监控数据..." -ForegroundColor Cyan
for ($i = 0; $i -lt 30; $i++) {
    Invoke-RestMethod "$BaseUrl/api/db/select1" -Method GET | Out-Null
    Invoke-RestMethod "$BaseUrl/api/db/list" -Method GET | Out-Null
}

Write-Host "步骤2：自动检查监控页可访问..." -ForegroundColor Cyan
$resp = Invoke-WebRequest "$BaseUrl/druid/index.html" -UseBasicParsing
if ($resp.StatusCode -eq 200) {
    Write-Host "[PASS] 监控首页可访问：$BaseUrl/druid/index.html" -ForegroundColor Green
} else {
    Write-Host "[FAIL] 监控首页不可访问，状态码：$($resp.StatusCode)" -ForegroundColor Red
}

Write-Host ""
Write-Host "请人工继续核验（半自动部分）：" -ForegroundColor Yellow
Write-Host "1) 浏览器打开 $BaseUrl/druid/index.html 并登录。"
Write-Host "2) 在 SQL 监控页确认存在 select/CRUD 语句记录。"
Write-Host "3) 在 URI 监控页确认 /api/db/select1 与 /api/db/list 有命中计数。"
Write-Host "4) 对结果截图，保存到 reports/ 目录。"
