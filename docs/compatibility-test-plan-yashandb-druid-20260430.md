# Druid × YashanDB 兼容性测试方案

文档版本：2026-04-30  
适用对象：对外发布/内部评审的“兼容层质量验收”  
测试工程：`yashandb-druid-compatibility-test`

## 1. 背景与目标

本测试面向 **Druid 连接池/监控/Wall 安全能力在 YashanDB 上的兼容性**。本轮兼容策略为：

- **URL 形态**：`jdbc:yasdb://...`
- **方言路径**：Druid 内部按 `DbType=oracle` 路径运行（Oracle 风格校验、SQLParser/Wall 走 Oracle Parser）。

核心目标（验收口径）：

- **可用性**：能稳定建连、执行 CRUD/事务/常用查询，不出现不可恢复卡死。
- **可观测性**：Stat（SQL/URI/慢 SQL）能形成证据。
- **安全性**：Wall 能对“必拦集”稳定拦截；对“合法语句集/手册语料”不出现明显误杀（以 YashanDB 已支持语法为准）。
- **韧性**：短暂 DB 故障后可恢复，恢复后并发回归不劣化。

## 2. 范围与边界

### 2.1 测试范围

- 连接池（借还、空闲校验、耗尽/等待/超时）
- 基础 SQL（DDL/DML/事务/JOIN/批量）
- Stat 监控（SQL/URI/慢 SQL）
- Wall（放行、拦截、误杀/漏杀、手册语料普查）
- 韧性恢复（停库/断网→恢复，恢复后并发回归）
- 适配改造点验证（URL→driver/dbType 推断、Oracle initCheck 兼容路径）

### 2.2 语法边界（重要）

- **仅测试 YashanDB 已支持的 SQL 语法形态**。
- 对“明显非 Oracle 方言”的语句（如 PostgreSQL/pgRouting、MySQL bit literal、`GROUP_CONCAT ... SEPARATOR` 等）不作为 Oracle 路径的兼容缺陷；该类语句在 Wall 普查中应归为 **Out-of-scope 语料** 或“需改写”。

## 3. 环境与前置条件

### 3.1 基线环境

- JDK：17
- Maven：3.x
- 服务端口：`18080`
- Druid 控制台：
  - `http://localhost:18080/druid/index.html`
  - Wall 页面：`http://localhost:18080/druid/wall.html`
- 健康检查：`GET /api/ping`

### 3.2 数据源配置（示例）

`application.yml` 中（可通过环境变量覆盖）：

- `spring.datasource.url=jdbc:yasdb://<host>:<port>/<service>?productName=Oracle`
- `spring.datasource.username`
- `spring.datasource.password`
- `spring.datasource.druid.max-active`
- `spring.datasource.druid.max-wait`
- `spring.datasource.druid.validation-query=select 1 from dual`
- `spring.datasource.druid.filter.stat.*`
- `spring.datasource.druid.filter.wall.*`

## 4. 六大块测试设计（用例、脚本、证据与验收标准）

> 脚本与接口映射以 `docs/compatibility-test-matrix.md` 为准；半自动流程参见 `docs/semi-auto-test-guide.md`。

### 4.1 模块1：连接池基础能力（Pool）

**目标**：验证借还连接、空闲校验、连接池耗尽时等待/超时行为符合配置；压力解除后能恢复。

| 用例ID  | 覆盖点           | 执行方式（脚本）                                                                     | 验收标准（PASS）                                                                   | 证据                   |
| ----- | ------------- | ---------------------------------------------------------------------------- | ---------------------------------------------------------------------------- | -------------------- |
| P-01  | 基础建连/校验       | 冒烟或 v3 脚本中的 `select1`/CRUD                                                   | 全部成功，无 5xx                                                                   | 控制台输出                |
| P-02  | 空闲后可用（驱逐/校验）  | `scripts/auto/run-auto-tests-p02-idle-evict.ps1`                             | 空闲等待后首个 `select1` 成功                                                         | 控制台输出                |
| P-03  | 并发压力（基础）      | `scripts/auto/run-auto-tests-p03-concurrency.ps1`                            | fail≈0、无卡死                                                                   | 控制台输出/可选 weburi.json |
| P-03B | 并发读写混合        | `scripts/auto/run-auto-tests-p03b-concurrency-mix.ps1`                       | fail=0 或低失败率且可解释；延迟可接受；无卡死                                                   | 脚本统计输出               |
| P-04  | 耗尽/maxWait 语义 | `scripts/auto/run-auto-tests-p04-pool-exhaustion.ps1`（依赖 `GET /api/db/hold`） | 能观测到等待/超时（`GetConnectionTimeoutException wait millis≈maxWait` 或明显延迟）；压力解除后恢复 | 应用日志 + 脚本输出          |

### 4.2 模块2：基础 SQL 能力（SQL）

**目标**：覆盖 DDL/DML/事务、多表 JOIN、批量、以及更真实的复杂查询与数据类型边界。

| 用例ID       | 覆盖点              | 脚本                                              | 验收标准（PASS）                           | 证据    |
| ---------- | ---------------- | ----------------------------------------------- | ------------------------------------ | ----- |
| S-01..S-04 | CRUD             | `scripts/auto/run-auto-tests-v3.ps1`            | 无 5xx；rows 符合预期                      | 控制台输出 |
| T-01       | 事务提交/回滚          | v3 脚本内置                                         | 行为符合预期                               | 控制台输出 |
| S-06       | JOIN             | `scripts/auto/run-auto-tests-v4.ps1`            | JOIN 返回包含从表字段                        | 控制台输出 |
| S-07       | 批量写              | v4                                              | rows=count，读可验证                      | 控制台输出 |
| S-08       | 多数据类型 DML + 复杂查询 | `scripts/auto/run-auto-tests-s08-datatypes.ps1` | 多类型列可插/改/删/查；返回可序列化（含 CLOB/BLOB/RAW） | 控制台输出 |

### 4.3 模块3：Stat 监控能力（Stat）

**目标**：证明 SQL/URI/慢 SQL 能被 Druid 统计并形成证据。

| 用例ID | 覆盖点        | 脚本                                                      | 验收标准（PASS）                                          | 证据                   |
| ---- | ---------- | ------------------------------------------------------- | --------------------------------------------------- | -------------------- |
| M-01 | SQL 监控可见   | v3 + 可选半自动 `scripts/semi-auto/run-semi-auto-m01-ui.ps1` | SQL/次数可见                                            | `/druid` 截图          |
| M-02 | URI 监控可见   | 由 P-03/P-03B 触发                                         | WebURI 计数增长                                         | 脚本输出 / `weburi.json` |
| M-03 | 慢 SQL 证据采集 | `scripts/auto/run-auto-tests-m03-slow-sql.ps1`          | before/after 证据落盘；ExecuteCount 增长；若阈值低则出现 slow-like | evidence JSON        |

### 4.4 模块4：Wall 安全能力（Wall）

**目标**：稳定验证“放行/必拦/误杀/漏杀”，并对手册语料做普查形成风险清单。

| 用例ID       | 覆盖点        | 脚本                                                                                         | 验收标准（PASS）                      | 证据                                    |
| ---------- | ---------- | ------------------------------------------------------------------------------------------ | ------------------------------- | ------------------------------------- |
| W-01       | 正常 SQL 放行  | 由 CRUD/并发脚本覆盖                                                                              | `wallBlocked=false`             | 控制台输出                                 |
| W-02       | 规则拦截（DROP） | v3 + 半自动 `scripts/semi-auto/run-semi-auto-w02-manual.ps1`                                  | `wallBlocked=true`；Wall 黑名单可见记录 | `wall.html` 截图/JSON                   |
| W-03       | 误杀集        | `scripts/auto/run-auto-tests-w03-wall-false-positive.ps1`                                  | 合法集不得被误拦（允许执行失败但不得 wallBlocked） | 控制台输出                                 |
| W-04       | 必拦集        | `scripts/auto/run-auto-tests-w04-wall-must-block.ps1`                                      | 必拦语句稳定 `wallBlocked=true`       | 控制台输出                                 |
| W-03/04 回归 | 一键回归       | `scripts/auto/run-auto-tests-wall-regression.ps1`                                          | 子脚本均 PASS                       | 控制台输出                                 |
| 普查         | 手册语料抽取+普查  | `scripts/tools/extract-yashan-manual-sql.ps1` + `scripts/tools/survey-wall-sql-corpus.ps1` | 生成 CSV 与报告，形成误杀/解析缺口清单          | `docs/wall-survey-report-20260430.md` |

### 4.5 模块5：韧性与恢复（Resilience/Recovery）

**目标**：短断可恢复；恢复后并发回归不劣化。

| 用例ID  | 覆盖点        | 脚本                                                                       | 验收标准（PASS）               | 证据         |
| ----- | ---------- | ------------------------------------------------------------------------ | ------------------------ | ---------- |
| R-01A | DB 中断→恢复观测 | `scripts/semi-auto/run-semi-auto-r01-db-outage.ps1`（建议带 `DbHost/DbPort`） | Fail>0 且 FirstRecover 有值 | Summary 输出 |
| R-01B | 恢复后并发回归    | 恢复后立即执行 P-03B（推荐）                                                        | fail=0 或低失败率且可解释；无卡死     | P-03B 输出   |
| R-02  | 异常 SQL 路径  | v3（E-01）                                                                 | 返回错误但连接池健康               | v3 输出      |
| R-03  | 应用重启恢复     | 重启后再跑冒烟/v3                                                               | 冒烟通过                     | 控制台输出      |

### 4.6 模块6：适配改造点（Adaptation）

**目标**：验证 `jdbc:yasdb:` 在 Druid 推断链路中表现正确（driver/dbType/oracle initCheck）。

| 用例ID      | 覆盖点          | 脚本                    | 验收标准（PASS）                                        | 证据   |
| --------- | ------------ | --------------------- | ------------------------------------------------- | ---- |
| A-01/A-02 | URL 推断       | v3：`/api/druid/infer` | driver=`com.yashandb.jdbc.Driver`，dbType=`oracle` | 接口输出 |
| A-03      | initCheck 路径 | 启动日志                  | 无 `not support oracle driver x.y`                 | 启动日志 |

## 5. 执行顺序（推荐）

1) `scripts/auto/run-auto-tests-v3.ps1`（门禁：适配推断+CRUD+事务+Wall(DROP)+异常路径+Stat）
2) `scripts/auto/run-auto-tests-v4.ps1`（JOIN/批量）
3) `scripts/auto/run-auto-tests-s08-datatypes.ps1`
4) `scripts/auto/run-auto-tests-m03-slow-sql.ps1`（生成证据 JSON）
5) Wall 回归：`scripts/auto/run-auto-tests-wall-regression.ps1`
6) 手册语料普查（周期性/需要时间）：抽取 + 普查 + 报告
7) 连接池专项：P-02 + P-04
8) 韧性：R-01A（半自动）→ R-01B（恢复后立刻跑 P-03B）

## 6. 证据包与汇报材料清单

建议统一归档到 `reports/`（或按你们规范）：

- 脚本控制台输出（可重定向到 txt）
- `/druid` 截图（SQL/URI/Wall 黑名单）
- M-03 evidence JSON（脚本落盘）
- Wall 普查报告：`docs/wall-survey-report-20260430.md`（及生成 CSV）
- R-01A Summary 输出（包含 FirstRecover）

## 7. 发布门禁（建议）

- **必须通过（P0）**：S-01..S-04、A-01..A-03、M-01、P-02、P-04、R-01A、R-01B、W-02、W-03、W-04
- **建议周期性执行（P1）**：手册语料普查（Wall survey）+ 报告更新
