# 半自动化测试操作说明（Druid + YashanDB）

## 1. 文档目的

本说明用于指导半自动化测试用例执行，明确：

- 哪些步骤可由脚本自动完成
- 哪些步骤需要人工配合
- 每个用例如何判定通过/失败

## 2. 目录约定

- 自动化脚本目录：`scripts/auto`
- 半自动脚本目录：`scripts/semi-auto`
- 测试证据建议目录：`reports`

## 3. 半自动用例清单

### 3.1 M-01（监控数据可见）半自动流程

对应脚本：`scripts/semi-auto/run-semi-auto-m01-ui.ps1`

#### 自动执行部分

1. 脚本自动调用接口，生成监控流量（`/api/db/select1`、`/api/db/list`）。
2. 脚本自动检查监控主页可访问性（`/druid/index.html`）。

#### 人工配合部分

1. 在浏览器登录 `http://localhost:18080/druid/index.html`。
2. 打开“SQL 监控”，确认有 SQL 记录和执行次数。
3. 打开“URI 监控”，确认 `/api/db/select1` 和 `/api/db/list` 有命中计数。
4. 对关键页面截图并保存到 `reports`（建议命名：`M01_sql.png`、`M01_uri.png`）。

#### 判定标准

- 通过（PASS）：监控页面可访问，且 SQL/URI 均有统计数据。
- 失败（FAIL）：页面不可访问或监控无数据。

### 3.2 W-02（注入拦截）半自动流程

对应脚本：`scripts/semi-auto/run-semi-auto-w02-manual.ps1`

#### 自动执行部分

1. 初始化测试表与基础数据环境。
2. 输出标准化人工执行步骤。

#### 人工配合部分

1. 确认 Wall 开关已启用（测试配置）。
2. 准备“字符串拼接 SQL”测试入口（仅测试环境使用，生产禁用）。
3. 提交注入样例（例如：`' OR '1'='1 --`）。
4. 观察接口响应和应用日志，核对是否被拦截。
5. 在 Druid 监控页查看 Wall 相关统计/异常记录（若可见）。
6. 记录是否出现误杀（合法 SQL 被拦截）。

#### 判定标准

- 通过（PASS）：注入样例被策略拦截，合法 SQL 不被误拦截。
- 失败（FAIL）：注入未拦截，或出现明显误杀。

## 4. 执行命令

在项目根目录的 PowerShell 中执行：

```powershell
# M-01 半自动
powershell -ExecutionPolicy Bypass -File .\scripts\semi-auto\run-semi-auto-m01-ui.ps1

# W-02 半自动
powershell -ExecutionPolicy Bypass -File .\scripts\semi-auto\run-semi-auto-w02-manual.ps1
```

## 5. 记录模板（建议）

```text
用例ID：
执行人：
执行时间：
环境信息（JDK/Maven/DB/驱动）：

自动执行结果：
人工观察结果：
截图/日志路径：
最终结论：PASS / FAIL / BLOCKED
备注：
```
