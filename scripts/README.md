# scripts 使用说明（Druid × YashanDB 兼容性测试）

本文档说明 `scripts/` 目录下各测试脚本的用途、自动化程度、运行方式、人工协助点，以及脚本输出（PASS/WARN/FAIL）与常见异常的解释。

> 约定：所有命令均在项目根目录 `E:\code\open_project\yashandb-druid-compatibility-test` 的 PowerShell 中执行。

## 0. 通用前置条件

### 0.1 服务与端口

- 测试应用（Spring Boot）默认：`http://localhost:18080`
- 健康检查：`GET /api/ping`
- Druid 控制台：
  - `http://localhost:18080/druid/index.html`
  - `http://localhost:18080/druid/wall.html`

### 0.2 PowerShell 统一运行方式

建议统一使用：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File <脚本路径> [参数...]
```

大多数脚本支持：

- `-BaseUrl http://localhost:18080`

### 0.3 典型“不是脚本问题”的问题

- **(404) 未找到**：
  - 说明你运行的测试应用是旧版本（缺少新接口/新逻辑）。
  - 处理：在项目根目录重新编译并重启应用，然后重试脚本。
    - `mvn -DskipTests package`
    - 按你的方式重启 Spring Boot
- **slow sql X millis** 大量日志：
  - 通常是 `application.yml` 中 `slow-sql-millis` 设置较低（如 1~5ms）导致的“日志噪声”。
  - 不影响脚本 PASS/FAIL 判定（除非你们有特殊日志门禁）。

## 1. 目录与脚本类别

- `scripts/auto/`：全自动脚本（可直接用于 CI / 日常回归）
- `scripts/semi-auto/`：半自动脚本（需要人工打开 UI 或人工做停库/恢复动作）
- `scripts/tools/`：工具脚本（语料抽取、普查、报告生成等）
- `scripts/auto/wall/`：Wall 相关语料与生成物目录（含 `generated/`）

## 2. 全自动脚本（scripts/auto）

### 2.1 run-auto-tests-v3.ps1（门禁：适配 + CRUD + 事务 + Wall(DROP) + 异常 + Stat 基础流量）

- **覆盖功能**：
  - 适配推断：`/api/druid/infer`（driver/dbType 推断）
  - 基础 SQL：建表/CRUD（S-01..S-04）
  - 事务：提交/回滚（T-01）
  - Wall：DROP 规则拦截（W-02，接口层验证）
  - 异常路径：故意错误 SQL（E-01 / R-02）
  - Stat：生成基础监控流量（M-01 的流量基础）
- **自动化程度**：全自动
- **运行命令**：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-v3.ps1
```

- **输出说明**：
  - 出现 `[PASS]` 表示该子用例通过。
  - 如出现 DB 侧 `YAS-xxxxx` 报错，多数是 SQL/对象存在性问题；脚本会按用例口径判定是否需要失败。

### 2.2 run-auto-tests-v4.ps1（v3 + JOIN/批量）

- **覆盖功能**：在 v3 的基础上增加
  - S-06：第二张表 + JOIN
  - S-07：批量插入
- **自动化程度**：全自动
- **运行命令**：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-v4.ps1
```

### 2.3 run-auto-tests-s08-datatypes.ps1（S-08：多数据类型 DML + 复杂 SELECT）

- **覆盖功能**：
  - 建表：`DRUID_COMPAT_TYPES`
  - 造数：多类型列（NUMBER/DECIMAL/VARCHAR2/NVARCHAR2/CHAR/DATE/TIMESTAMP/CLOB/BLOB/RAW/NULL）
  - DML：insert/update/delete（含按不同类型条件删除）
  - 复杂 SELECT：子查询/聚合/CASE/排序/ROWNUM 等
  - 序列化：CLOB/BLOB/RAW 安全返回（避免 JSON 序列化异常）
- **自动化程度**：全自动
- **运行命令**：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-s08-datatypes.ps1 -BaseUrl http://localhost:18080
```

- **可能出现的提示**：
  - `YAS-02013 name is already used by an existing object`：说明表已存在（幂等建表场景），一般不影响测试。
  - 若出现 404：说明应用未重启到新版本（缺少 `/api/db/types/*` 接口），需 rebuild + restart。

### 2.4 run-auto-tests-m03-slow-sql.ps1（M-03：慢 SQL 证据采集）

- **覆盖功能**：
  - 拉取 `/druid/sql.json` before/after
  - 触发一批 SQL（含复杂查询与 DML）
  - 断言 `ExecuteCount` 总和增加
  - 基于 `MaxTimespan/LastSlowParameters` 推断 slow-like 证据（避免依赖不存在的 `SlowCount` 字段）
  - 落盘 evidence JSON 到 `scripts/auto/output/`
- **自动化程度**：全自动（但依赖你将 `slow-sql-millis` 设得足够低时更容易看到慢证据）
- **运行命令**：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-m03-slow-sql.ps1 -BaseUrl http://localhost:18080
```

- **输出说明**：
  - `[PASS]` 代表 evidence 生成与统计断言通过。
  - 如出现 `[WARN] slow-like count did not increase`：可能是重复运行同类 SQL 导致计数不再增加，或阈值偏高；只要 `count > 0` 且 evidence 落盘，一般仍判定 PASS。

### 2.5 run-auto-tests-p02-idle-evict.ps1（P-02：空闲后可用）

- **覆盖功能**：等待跨过一次 idle-check/evict 周期后再 `select1`，验证空闲连接不坏死。
- **自动化程度**：全自动
- **运行命令**：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-p02-idle-evict.ps1 -BaseUrl http://localhost:18080
```

### 2.6 run-auto-tests-p03-concurrency.ps1（P-03：并发压力基础）

- **覆盖功能**：并发请求（以读为主），统计失败数与延迟分布（脚本内输出）。
- **自动化程度**：全自动
- **运行命令**：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-p03-concurrency.ps1 -BaseUrl http://localhost:18080
```

### 2.7 run-auto-tests-p03b-concurrency-mix.ps1（P-03B：并发读写混合）

- **覆盖功能**：
  - 并发混合端点：`select1/list/insert/update/delete`
  - 独立 ID 段避免冲突
  - 输出总请求数、每类操作成功率、延迟分位（p50/p95/p99/max）
  - 可选校验 WebURI 计数增长（Stat/URI 证据）
- **自动化程度**：全自动
- **运行命令**：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-p03b-concurrency-mix.ps1 -BaseUrl http://localhost:18080
```

- **输出解读**：
  - `Total requests ... fail: 0`：理想通过形态。
  - `Latency percentiles`：用于汇报系统在并发下的性能分布。

### 2.8 run-auto-tests-p04-pool-exhaustion.ps1（P-04：连接池耗尽 / maxWait 语义）

- **覆盖功能**：
  - 并发调用 `GET /api/db/hold` 占用连接（模拟长请求），把池打满
  - 在压力期间探针 `select1` 观察等待/超时
  - 压力解除后再次验证 `select1` 恢复
- **自动化程度**：全自动
- **运行命令**：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-p04-pool-exhaustion.ps1 -BaseUrl http://localhost:18080
```

- **异常说明**：
  - 若提示：`/api/db/hold not found (404)`：说明应用未重启到包含 `GET /api/db/hold` 的新版本；需 rebuild + restart。
  - 观测到 `GetConnectionTimeoutException wait millis ~ maxWait`：这是预期证据（证明 maxWait 生效）。

### 2.9 Wall 自动回归脚本

#### run-auto-tests-w03-wall-false-positive.ps1（W-03：误杀集）

- **覆盖功能**：对合法 SQL 集合逐条执行，断言不得被 Wall 拦截（`wallBlocked=false`）。
- **自动化程度**：全自动
- **运行命令**：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-w03-wall-false-positive.ps1 -BaseUrl http://localhost:18080
```

- **输出说明**：
  - 允许出现“执行失败”（对象不存在/语法在 DB 侧不通过），但只要 `wallBlocked=false` 就不算误杀。

#### run-auto-tests-w04-wall-must-block.ps1（W-04：必拦集）

- **覆盖功能**：对危险 SQL 集合逐条执行，断言必须被拦截（`wallBlocked=true`）。
- **自动化程度**：全自动
- **运行命令**：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-w04-wall-must-block.ps1 -BaseUrl http://localhost:18080
```

#### run-auto-tests-wall-regression.ps1（W-03 + W-04 一键回归）

- **覆盖功能**：组合执行 W-03 与 W-04（子进程方式保证退出码）。
- **自动化程度**：全自动
- **运行命令**：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-wall-regression.ps1 -BaseUrl http://localhost:18080
```

## 3. 半自动脚本（scripts/semi-auto）

> 半自动脚本的完整操作细节也可参考 `docs/semi-auto-test-guide.md`。

### 3.1 run-semi-auto-m01-ui.ps1（M-01：Stat UI 取证）

- **覆盖功能**：自动生成监控流量；人工打开 Druid UI 验证 SQL/URI 统计可见并截图。
- **自动化程度**：半自动（需要人工截图）
- **运行命令**：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\semi-auto\run-semi-auto-m01-ui.ps1
```

- **人工协助步骤**：
  - 打开 `http://localhost:18080/druid/index.html`
  - 进入 SQL 监控与 URI 监控页面，确认有统计并截图保存

### 3.2 run-semi-auto-w02-manual.ps1（W-02：Wall 黑名单 UI 取证）

- **覆盖功能**：触发一条必拦 SQL（DROP），并要求人工在 `wall.html` 黑名单中找到并截图。
- **自动化程度**：半自动（需要人工 UI 取证）
- **运行命令**：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\semi-auto\run-semi-auto-w02-manual.ps1
```

- **人工协助步骤**：
  - 打开 `http://localhost:18080/druid/wall.html`
  - 在黑名单中搜索本次 DROP 语句关键字并截图

### 3.3 run-semi-auto-r01-db-outage.ps1（R-01A：停库/断网 → 恢复探针）

- **覆盖功能**：
  - 周期性调用 `/api/db/select1` 作为探针
  - 观测中断出现（FAIL>0）与恢复出现（FirstRecover 有值）
  - 可选：同时打印 DB 端口连通性（`tcp=OK/FAIL`）
- **自动化程度**：半自动（需要人工在脚本窗口内执行“停库/恢复”动作）
- **运行命令（推荐带端口探测）**：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\semi-auto\run-semi-auto-r01-db-outage.ps1 `
  -BaseUrl http://localhost:18080 `
  -DurationSec 100 `
  -DbHost 172.16.90.67 `
  -DbPort 1688
```

- **人工协助步骤**：
  - 脚本启动后，按提示关闭 DB（或阻断网络/端口）
  - 观察脚本出现 `last=FAIL`（以及 `tcp=FAIL`，如果启用端口探测）
  - 10~20 秒后恢复 DB
  - 观察脚本恢复到 `last=OK`，并在 Summary 看到 `FirstRecover` 非空

- **输出解读**：
  - `== Summary ==` 中：
    - `Fail > 0` 且 `FirstRecover != <none>`：PASS
    - `Fail > 0` 但 `FirstRecover == <none>`：窗口内没恢复到位（延长 Duration 或确认 DB 真的起来）

## 4. 工具脚本（scripts/tools）

### 4.1 extract-yashan-manual-sql.ps1（手册语料抽取）

- **用途**：从《SQL参考手册》Markdown 的 sql/plsql 围栏抽取语句，生成语料文件。
- **自动化程度**：全自动（依赖你提供手册根目录）
- **运行方式**：脚本支持参数/环境变量（按脚本内说明）
- **输出**：
  - 语料：`scripts/auto/wall/generated/manual-sql-corpus.txt`
  - 可选自检：`-SelfCheck` 会输出抽取统计信息（md 文件数、语句数等）

### 4.2 survey-wall-sql-corpus.ps1（Wall 语料普查）

- **用途**：对语料逐条调用 `sql/execute`，统计 `wallBlocked` / `success` / `selectLike` 等并生成 CSV。
- **自动化程度**：全自动（但语料多，运行时间较长）
- **输出**：
  - CSV：`scripts/auto/wall/generated/wall-survey-*.csv`
  - 汇报用报告：见 `docs/wall-survey-report-20260430.md`

## 5. 如何保存“可汇报证据”

建议将脚本输出重定向到文件，便于汇报与归档：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto\run-auto-tests-p03b-concurrency-mix.ps1 > .\reports\p03b-20260430.txt
```

半自动用例建议补充截图：

- M-01：SQL/URI 监控页截图
- W-02：Wall 黑名单页截图

