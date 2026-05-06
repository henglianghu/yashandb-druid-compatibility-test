# Druid × YashanDB 兼容性测试报告

报告日期：2026-04-30  
报告范围：本轮 Druid（Oracle 方言路径）兼容 YashanDB 的改造验证与测试工程回归  
测试工程：`yashandb-druid-compatibility-test`

## 1. 结论摘要

### 1.1 总体结论

在本轮“最小改动打通 Oracle 路径”的兼容策略下，结合 6 大块测试结果：

- **核心功能可用**：连接池、CRUD/事务、JOIN/批量、多数据类型 DML 与复杂查询均可稳定执行。
- **核心风险已覆盖**：连接池耗尽/maxWait 语义可观测；DB 短断可恢复；恢复后并发回归 0 失败。
- **可观测性达标**：Stat（SQL/URI/慢 SQL）可形成证据（含 before/after JSON）。
- **Wall 已建立门禁与普查机制**：W-03/W-04 回归可自动跑；已完成《SQL参考手册》语料普查并输出详细报告与逐条分析表。

### 1.2 重要说明（边界）

- 本轮按 `DbType=oracle` 路径运行，**不以“Oracle 100% 语法兼容”作为验收目标**。
- Wall 语法覆盖以 **YashanDB 已支持语法**为准；对明显非 Oracle 方言语句（PostgreSQL/MySQL 等）在普查中按 Out-of-scope 处理。

## 2. 测试环境与配置

### 2.1 环境基线

- OS：Windows 10（执行端）
- JDK：17
- Maven：3.x
- 服务端口：`18080`
- Druid 控制台：`http://localhost:18080/druid/index.html`

### 2.2 数据源（示例）

- URL：`jdbc:yasdb://172.16.90.67:1688/REGRESS?productName=Oracle`
- 用户名/密码：`druid_db / ******`

### 2.3 关键 Druid 参数（摘录）

- `max-active: 8`
- `max-wait: 5000`
- `validation-query: select 1 from dual`
- `test-on-borrow: true`
- `test-while-idle: true`
- `time-between-eviction-runs-millis: 10000`
- `filter.stat.log-slow-sql: true`（本轮为便于证据，阈值较低，日志较多）
- `filter.wall.config.drop-table-allow: false`

## 3. 执行清单（脚本→覆盖→结果）

> 说明：脚本覆盖关系与用例定义详见 `docs/compatibility-test-matrix.md`；半自动步骤详见 `docs/semi-auto-test-guide.md`。

### 3.1 模块1：连接池基础能力（Pool）

#### P-02 空闲后可用

- **脚本**：`scripts/auto/run-auto-tests-p02-idle-evict.ps1`
- **覆盖**：空闲等待跨过一次 idle-check/evict 周期后再执行 `select1`
- **结果**：PASS（空闲等待后首个请求成功）
- **证据**：脚本输出：`[PASS] P-02 idle wait did not break connectivity.`

#### P-04 连接池耗尽 / maxWait 行为

- **脚本**：`scripts/auto/run-auto-tests-p04-pool-exhaustion.ps1`
- **覆盖**：并发调用 `GET /api/db/hold` 占用连接，将池打满；探针请求观测等待/超时；解除压力后验证恢复
- **结果**：PASS
- **关键证据点**（应用日志）：
  - `GetConnectionTimeoutException: wait millis ~5001, active 8, maxActive 8`
  - 与 `max-wait=5000` 和 `max-active=8` 一致，证明耗尽场景下等待/超时语义符合配置

#### P-03B 并发读写混合（亦用于 R-01B）

> 本项在“模块5 R-01B”中以恢复后回归执行，见 §3.5。

### 3.2 模块2：基础 SQL 能力（SQL）

#### v3：核心 CRUD/事务/基础验证

- **脚本**：`scripts/auto/run-auto-tests-v3.ps1`
- **覆盖**：
  - A-01/A-02（推断）、S-01..S-04（CRUD）、T-01（事务）
  - W-02（DROP 拦截接口层验证）
  - E-01/R-02（异常 SQL 路径）
  - M-01（Stat 基础流量）
- **结果**：PASS（本轮作为基础门禁脚本执行通过）
- **证据**：脚本输出 + `/druid` 可视化页面（可选截图）

#### v4：JOIN/批量增强

- **脚本**：`scripts/auto/run-auto-tests-v4.ps1`
- **覆盖**：S-06（JOIN）、S-07（批量插入）
- **结果**：PASS

#### S-08：多数据类型 DML + 复杂查询

- **脚本**：`scripts/auto/run-auto-tests-s08-datatypes.ps1`
- **覆盖**：
  - 建表 `DRUID_COMPAT_TYPES`
  - 多类型 insert/update/delete（含按类型条件删除）
  - 复杂 SELECT（子查询/聚合/CASE/排序/ROWNUM）
  - 结果集包含 CLOB/BLOB/RAW 的可序列化输出验证
- **结果**：PASS（脚本输出：`[PASS] S-08 data types suite done.`）

### 3.3 模块3：Stat 监控能力（Stat）

#### M-01：SQL/URI 监控可见（自动+可选半自动截图）

- **脚本**：
  - 自动流量：`scripts/auto/run-auto-tests-v3.ps1`
  - 可选半自动截图：`scripts/semi-auto/run-semi-auto-m01-ui.ps1`
- **覆盖**：SQL 监控（次数/语句）、URI 监控（接口命中）
- **结果**：PASS（监控数据可见）
- **证据**：建议保留 `/druid` 页面截图（SQL/URI）

#### M-03：慢 SQL 采集（自动证据）

- **脚本**：`scripts/auto/run-auto-tests-m03-slow-sql.ps1`
- **覆盖**：
  - 抓取 `/druid/sql.json` before/after
  - 触发一批复杂查询与 DML
  - 断言 ExecuteCount 增长；基于 `MaxTimespan/LastSlowParameters` 推断 slow-like 证据
  - 落盘 evidence JSON
- **结果**：PASS
- **证据**：
  - `scripts/auto/output/m03-sql-before-*.json`
  - `scripts/auto/output/m03-sql-after-*.json`

### 3.4 模块4：Wall 安全能力（Wall）

#### W-02：DROP 规则拦截（半自动 UI 取证）

- **脚本**：
  - 接口层触发（含在 v3 中）：`scripts/auto/run-auto-tests-v3.ps1`
  - 半自动 UI：`scripts/semi-auto/run-semi-auto-w02-manual.ps1`
- **覆盖**：
  - 执行必拦 SQL（DROP TABLE ..._NOT_EXIST）
  - 验证 `wallBlocked=true`
  - 在 `druid/wall.html` 黑名单中可见记录（截图取证）
- **结果**：PASS

#### W-03：误杀集（False Positive）

- **脚本**：`scripts/auto/run-auto-tests-w03-wall-false-positive.ps1`
- **覆盖**：合法 SQL 集合（包含手册风格复杂 SELECT）
- **验收口径**：不得出现 `wallBlocked=true`（执行失败允许，但不算 Wall 误杀）
- **结果**：PASS

#### W-04：必拦集（Must Block）

- **脚本**：`scripts/auto/run-auto-tests-w04-wall-must-block.ps1`
- **覆盖**：危险 SQL 集合（与当前 Wall 策略一致）
- **验收口径**：必须 `wallBlocked=true`
- **结果**：PASS

#### Wall 回归一键

- **脚本**：`scripts/auto/run-auto-tests-wall-regression.ps1`
- **覆盖**：W-03 + W-04（子进程执行）
- **结果**：PASS

#### Wall 手册语料普查（重点报告纳入）

- **抽取脚本**：`scripts/tools/extract-yashan-manual-sql.ps1`
  - **结果**：从《SQL参考手册》Markdown 抽取得到 **2482** 条唯一 SQL（见 Wall 报告）
- **普查脚本**：`scripts/tools/survey-wall-sql-corpus.ps1`
  - **结果**：生成 CSV 与摘要报告
- **普查报告（本报告纳入并引用）**：
  - `docs/wall-survey-report-20260430.md`

**Wall 普查结论摘要**（来自 `wall-survey-report-20260430.md`）：

- SQL 总条数：**2482**
- Wall 拦截：**677**
- SELECT-like：**1234**
- **SELECT-like 且 wallBlocked：75**（重点）
  - 75 条均含 `sql injection violation`，多为 **Oracle Parser 解析失败**导致 Wall 拦截
  - 逐条分析表已给出：Oracle 是否支持（是/否/部分/未知）、原因分析、白名单可行性建议

> 详细的 75 条逐条分析与分组统计请直接参见该报告（本报告不重复粘贴全部长表，避免篇幅失控）。

### 3.5 模块5：韧性与恢复（Resilience/Recovery）

#### R-01A：数据库短时中断→恢复观测（探针）

- **脚本**：`scripts/semi-auto/run-semi-auto-r01-db-outage.ps1`
- **方式**：运行探针期间人工关闭 DB 进程，等待出现失败；再启动 DB，观测恢复
- **结果**：PASS
- **关键证据**（Summary 输出）：
  - `Total probes : 67`
  - `Success      : 64`
  - `Fail         : 3`
  - `FirstFailAt  : 2026-04-30T20:17:14`
  - `FirstRecover : 2026-04-30T20:17:40`
  - `[PASS] Outage observed and recovery observed.`

#### R-01B：恢复后并发回归

- **脚本**：`scripts/auto/run-auto-tests-p03b-concurrency-mix.ps1`
- **执行时机**：R-01A PASS 后立即执行
- **结果**：PASS（恢复后并发 0 失败）
- **关键证据**（脚本输出摘要）：
  - `Total requests: 1000, ok: 1000, fail: 0`
  - 各操作 failRate=0%
  - `Latency percentiles` 已输出（p50/p95/p99/max）
  - `weburi counters increased (mixed endpoints)` → PASS

#### R-02：异常 SQL 路径

- **脚本**：`scripts/auto/run-auto-tests-v3.ps1`（E-01/R-02）
- **覆盖**：故意错误 SQL（非法表/对象）返回错误，但连接池不进入不可用状态
- **结果**：PASS

#### R-03：应用重启恢复

- **方式**：重启服务后重跑冒烟/v3
- **结果**：PASS（本轮执行过程中多次触发 dispatcher 初始化并可继续正常跑脚本）

### 3.6 模块6：适配改造点（Adaptation）

- **脚本**：`scripts/auto/run-auto-tests-v3.ps1`（`/api/druid/infer`）
- **结果**：PASS
- **关键证据口径**：
  - `JdbcUtils.getDriverClassName(url) = com.yashandb.jdbc.Driver`
  - `JdbcUtils.getDbType(url,null) = oracle`
  - 启动与测试过程中未出现 `not support oracle driver x.y`（initCheck 兼容路径生效）


## 4.单元测试
Druid 主仓单测回归：在 JDK 17 环境执行 mvn test，Reactor 全模块（含 Boot2/Boot3/Boot4 starter）均 SUCCESS，Failures=0 Errors=0。 
单元测试打印信息如下：

[INFO] Tests run: 1, Failures: 0, Errors: 0, Skipped: 0, Time elapsed: 0.227 s - in com.alibaba.druid.spring.boot4.testcase.Issue1796TestCase
[INFO]
[INFO] Results:
[INFO]
[INFO] Tests run: 6, Failures: 0, Errors: 0, Skipped: 0
[INFO]
[INFO] ------------------------------------------------------------------------
[INFO] Reactor Summary:
[INFO]
[INFO] druid-parent 1.2.28 ................................ SUCCESS [  0.633 s]
[INFO] druid 1.2.28 ....................................... SUCCESS [01:50 min]
[INFO] druid-spring-boot-starter 1.2.28 ................... SUCCESS [  6.308 s]
[INFO] druid-wrapper 1.2.28 ............................... SUCCESS [  0.097 s]
[INFO] druid-demo-petclinic 2.7.18 ........................ SUCCESS [  2.158 s]
[INFO] druid-spring-boot-3-starter 1.2.28 ................. SUCCESS [  5.251 s]
[INFO] druid-spring-boot-4-starter 1.2.28 ................. SUCCESS [  5.916 s]
[INFO] ------------------------------------------------------------------------
[INFO] BUILD SUCCESS
[INFO] ------------------------------------------------------------------------
[INFO] Total time:  02:10 min
[INFO] Finished at: 2026-05-06T15:08:22+08:00
[INFO] ------------------------------------------------------------------------
PS E:\code\open_project\druid>
  

## 5. 风险、问题与建议

### 5.1 Wall 解析缺口的定位与处理建议

Wall 普查中 “SELECT-like 且 wallBlocked=75” 的主因是 **Druid Oracle Parser 解析覆盖不足/语法差异**。建议：

- 将报告中的“Oracle 支持但 parser 失败”的语句作为 **P0 兼容缺口清单**，逐条最小复现并推动 Druid Parser/Wall 修复或给出改写建议。
- 对“明显非 Oracle 方言”的语句作为 Out-of-scope 语料过滤，避免污染 KPI。

### 5.2 发布建议

可对外进行发布，但建议在当前完成的测试证据集下，对测试发现的不兼容项进行说明。


## 6. 附件与引用

- 测试矩阵：`docs/compatibility-test-matrix.md`
- 半自动说明：`docs/semi-auto-test-guide.md`
- Wall 手册语料普查报告：`docs/wall-survey-report-20260430.md`
