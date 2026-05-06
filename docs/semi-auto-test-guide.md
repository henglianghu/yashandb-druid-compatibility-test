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



## 3. 全自动化测试用例

//进入测试程序的目录

cd E:\code\open_project\yashandb-druid-compatibility-test

//启动测试程序

mvn -DskipTests spring-boot:run

//基础门禁（适配推断 + CRUD + 事务 + Wall(DROP) + 异常 + Stat 基础流量）

powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-v3.ps1

//增强 SQL（JOIN + 批量）

powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-v4.ps1

//数据类型 DML + 复杂查询（S-08）

powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-s08-datatypes.ps1 -BaseUrl http://localhost:18080

//连接池专项（P-02 ）

powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-p02-idle-evict.ps1 -BaseUrl http://localhost:18080

//连接池专项（P-04）

powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-p04-pool-exhaustion.ps1 -BaseUrl http://localhost:18080

//并发（P-03 + P-03B）

powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-p03-concurrency.ps1 -BaseUrl http://localhost:18080

//并发（P-03 + P-03B）

powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-p03b-concurrency-mix.ps1 -BaseUrl http://localhost:18080

//Stat 慢 SQL 证据（M-03）

powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-m03-slow-sql.ps1 -BaseUrl http://localhost:18080

//Wall 回归（W-03 + W-04 一键）

powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-wall-regression.ps1 -BaseUrl http://localhost:18080

//Wall 手册语料“全量普查”（耗时较长，建议按需/周期性跑）

$env:YASHANDB_SQL_MANUAL_ROOT = "D:\MySpace\YaShanDB\用户手册\SQL参考手册"

powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\tools\extract-yashan-manual-sql.ps1 -SelfCheck

//再普查

powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\tools\survey-wall-sql-corpus.ps1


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

### 3.2 W-02（Wall 拦截）半自动流程

对应脚本：`scripts/semi-auto/run-semi-auto-w02-manual.ps1`

#### 自动执行部分

1. `POST /api/db/init` 确保主表存在。
2. `POST /api/db/sql/execute` 执行一条**必定触发 Wall** 的 SQL（当前为 `DROP TABLE ..._NOT_EXIST`，依赖 `drop-table-allow=false`）。
3. 打印 JSON 响应；若 `wallBlocked=true` 则自动步骤判定为通过，否则先排查 Wall 配置。

#### 人工配合部分

1. 确认 Wall 开关已启用（`spring.datasource.druid.filter.wall` 配置）。
2. 打开 `.../druid/wall.html`，在「SQL防护统计 - 黑名单」中搜索本次 DROP 语句关键字并截图（建议 `reports/W02_wall_blacklist.png`）。
3. 可选：打开 `.../druid/wall.json` 搜索同样关键字并截图。
4. 若团队仍要求验证**字符串拼接注入**，可在测试环境单独构造入口；本仓库默认以 DROP 规则做稳定、可重复的拦截取证。

#### 判定标准

- 通过（PASS）：`wallBlocked=true`，且 Wall 黑名单/JSON 中可见对应拦截记录（或团队认可的等价证据）。
- 失败（FAIL）：`wallBlocked=false`，或黑名单无对应记录且无法解释。

### 3.3 W-03 / W-04（误杀与必拦）自动化说明

对应脚本：

- `scripts/auto/run-auto-tests-w03-wall-false-positive.ps1`（默认跑 `wall/w03-legal-sql.txt` + `wall/w03-yashan-syntax.txt`）
- `scripts/auto/run-auto-tests-w04-wall-must-block.ps1`（`wall/w04-wall-must-block.txt`）
- 一键：`scripts/auto/run-auto-tests-wall-regression.ps1`

说明：W-03 只断言 **不得被 Wall 误拦**（`wallBlocked=false`）；SQL 在 YashanDB 上执行失败（语法/对象不存在）仍可能打印 WARN，但不作为失败条件。W-04 断言 **必须拦截**（`wallBlocked=true`），与当前 `application.yml` 中 Wall 策略保持一致。

若需对齐 **YashanDB《SQL参考手册》全文语法形态**（产品侧，而非业务 SQL），请阅读 **`docs/wall-yashan-syntax-coverage.md`**，使用 `scripts/tools/extract-yashan-manual-sql.ps1` + `survey-wall-sql-corpus.ps1` 做「语料抽取 + Wall 普查报告」。

## 4. 执行命令

在项目根目录的 PowerShell 中执行：

```powershell
# M-01 半自动
powershell -ExecutionPolicy Bypass -File .\scripts\semi-auto\run-semi-auto-m01-ui.ps1

# W-02 半自动
powershell -ExecutionPolicy Bypass -File .\scripts\semi-auto\run-semi-auto-w02-manual.ps1

# W-03 + W-04 自动化（Wall 回归）
powershell -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-wall-regression.ps1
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
