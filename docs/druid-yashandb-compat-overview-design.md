# Druid × YashanDB 兼容改造概要设计（最小改动方案）

> 文档目的：沉淀本轮为 **Druid 兼容 YashanDB（Oracle 方言路径）**所做的最小改造方案、决策过程、实现细节与改动清单，便于评审、复盘与后续演进。

## 1. 背景与问题

YashanDB 对外宣称兼容 Oracle SQL，但其 JDBC 驱动为 `com.yashandb.jdbc.*`，URL 形态为 `jdbc:yasdb://...`。在 Druid 的默认逻辑中存在两类阻塞点：

- **driver 推断缺失**：Druid 在某些场景（如仅给 URL，不显式配置 `driverClassName`）需要通过 `JdbcUtils.getDriverClassName(url)` 推断 driver；未覆盖 `jdbc:yasdb:` 时会推断失败。
- **Oracle 驱动版本校验误伤**：当 `dbType=oracle` 时，`DruidDataSource.initCheck()` 会对 JDBC 驱动主版本做 Oracle 特有校验（`driver.getMajorVersion() < 10` 则拒绝）。YashanDB JDBC 的版本号不等价于 Oracle JDBC 的版本语义，可能导致 **误判为“不支持 oracle driver x.y”**。

本轮目标是在尽量不引入大范围侵入改动的前提下，让 Druid 能在“Oracle 方言路径”上稳定运行 YashanDB（连接池、Stat、Wall 等）。

## 2. 目标与非目标

### 2.1 目标

- **URL/Driver 推断**：对 `jdbc:yasdb:` 形式的 URL 能推断出 `com.yashandb.jdbc.Driver`。
- **DbType 路径选择**：对 `jdbc:yasdb:` 形式的 URL，DbType 选择走 **Oracle 语法路径**（`DbType.oracle`），保证与现有 Oracle 生态（Stat/Wall/SQLParser）路径一致。
- **连接池 initCheck 不误伤**：在 `dbType=oracle` 且 driver 为 YashanDB 驱动时，跳过 Oracle JDBC 版本号校验，避免启动失败。
- **可回归**：新增单测覆盖上述推断与 dbType 选择逻辑。

### 2.2 非目标（本轮不做）

- 不新增独立 `DbType.yashandb`（这会牵涉 SQLParser、Wall、Dialect 适配、统计维度等更多模块，改动面大）。
- 不在 Druid 内实现 YashanDB 专用 SQL 方言解析/重写（仍以 Oracle 路径为主）。
- 不以“100% Oracle 语法兼容”作为验收目标；Wall 的“误杀/漏杀”以 **YashanDB 已支持语法**为准，在外部测试工程做语料普查与回归。

## 3. 改造方案对比与决策过程

### 3.1 方案 A：引入新 DbType（`yashandb`）

**思路**：在 Druid 中新增 `DbType.yashandb`，并为 SQLParser/Wall/Stat/方言能力提供分支。

- **优点**：语义清晰，可逐步完善 YashanDB 专属方言解析与能力边界。
- **缺点**：改动面极大，涉及 parser、wall、stat、dialect、常量枚举、文档与兼容矩阵；本轮周期与风险不可控。

结论：不符合本轮“尽快打通、最小改动”的目标。

### 3.2 方案 B：保持 `DbType.oracle`，但对 Wall/Parser 做大规模语法扩展

**思路**：仍走 Oracle DbType，但为 Druid SQLParser/Wall 大量补齐“YashanDB 扩展语法”。

- **优点**：最终体验好，Wall 对 YashanDB 语法误杀更少。
- **缺点**：需要系统化语法覆盖与大量 parser patch；难以在短周期内保证质量，且需要大量回归语料。

结论：作为后续演进方向，但不作为本轮首选落地。

### 3.3 方案 C（最终选择）：最小改动打通 Oracle 路径

**思路**：

1) 在 `JdbcUtils` 中补齐 `jdbc:yasdb:` 的 driver 推断与 dbTypeRaw 推断；
2) 在 `DruidDataSource.initCheck()` 的 Oracle 分支中，对 `com.yashandb.jdbc.*` 驱动 **跳过 Oracle JDBC 版本号校验**；
3) 新增单测确保行为稳定。

- **优点**：改动集中、风险可控；不影响其他数据库路径；可快速验证连接池/Stat/Wall 的基本可用性。
- **缺点**：YashanDB 的非 Oracle 语法仍可能触发 Wall/Parser 的误杀或解析失败，需要外部测试工程做语料覆盖与回归（本轮已在 `yashandb-druid-compatibility-test` 中完成）。

结论：本轮采用方案 C，后续如需更精细的方言能力再评估方案 A/B 的分阶段引入。

## 4. 详细设计（最终方案）

### 4.1 URL → DriverClassName 推断

在 `JdbcUtils.getDriverClassName(String rawUrl)` 中新增分支：

- 当 `rawUrl.startsWith("jdbc:yasdb:")` 时，返回 `com.yashandb.jdbc.Driver`。

目的：支持只配置 URL、不显式配置 driverClassName 的场景，让数据源能正确加载 YashanDB JDBC。

### 4.2 URL → DbType 推断（走 Oracle 路径）

在 `JdbcUtils.getDbTypeRaw(String rawUrl, String driverClassName)` 中新增分支：

- 当 `rawUrl.startsWith("jdbc:yasdb:")` 时，返回 `DbType.oracle`。

目的：让 Druid 的后续能力（尤其是 Wall/SQLParser/validationQueryCheck）走 Oracle 路径，保持行为一致性。

### 4.3 `DruidDataSource.initCheck()` 的 Oracle 版本校验兼容

在 `DruidDataSource.initCheck()` 的 `dbType == DbType.oracle` 分支：

- 原逻辑：若 `driver.getMajorVersion() < 10`，抛异常：`not support oracle driver x.y`。
- 新逻辑：若 driverClassName 以 `com.yashandb.jdbc.` 开头，则视为“Oracle 兼容但非 Oracle 官方 JDBC”，**跳过**上述校验；其余情况保持不变。

目的：避免 YashanDB JDBC 因版本号语义不同而被误拒绝，同时维持对真正 Oracle JDBC 的原有安全校验。

### 4.4 回归测试

新增单测 `JdbcUtils_driver.test_yashandb()`，覆盖：

- `JdbcUtils.getDriverClassName("jdbc:yasdb://...") == "com.yashandb.jdbc.Driver"`
- `JdbcUtils.getDbTypeRaw(...) == DbType.oracle`
- `JdbcUtils.getDbType(...)` 也应返回 Oracle 语义

## 5. 修改清单（文件 & 函数）

以下为 Druid 主仓（`E:\code\open_project\druid`）改动点：

1. `core/src/main/java/com/alibaba/druid/util/JdbcUtils.java`
   - **函数**：`getDriverClassName(String rawUrl)`
     - 新增：识别 `jdbc:yasdb:` → 返回 `com.yashandb.jdbc.Driver`
   - **函数**：`getDbTypeRaw(String rawUrl, String driverClassName)`
     - 新增：识别 `jdbc:yasdb:` → 返回 `DbType.oracle`

2. `core/src/main/java/com/alibaba/druid/pool/DruidDataSource.java`
   - **函数**：`initCheck()`
     - 新增：当 `dbType=oracle` 且 `driverClassName` 前缀为 `com.yashandb.jdbc.` 时，跳过 Oracle JDBC majorVersion 校验。

3. `core/src/test/java/com/alibaba/druid/bvt/utils/JdbcUtils_driver.java`
   - **新增用例**：`test_yashandb()`

## 6. 验证与证据（与本测试工程联动）

虽然上述改造发生在 Druid 主仓，但本轮验证在 `yashandb-druid-compatibility-test` 中以“6 大块矩阵”完成，形成可汇报证据（连接池/Stat/Wall/韧性/类型等）。

建议保留的关键证据点（示例）：

- **P-04 连接池耗尽/maxWait**：能观测到 `GetConnectionTimeoutException` 且 `wait millis` 与 `max-wait` 一致。
- **R-01A 中断→恢复**：Summary 中 `Fail>0` 且 `FirstRecover` 有值（中断与恢复均被观测）。
- **R-01B 恢复后并发回归**：P-03B `fail=0` 且 `weburi counters increased`。

## 7. 风险与后续演进

- **Wall/Parser 误杀/解析失败**：由于仍走 Oracle 路径，YashanDB 的非 Oracle 语法可能被误杀或解析失败。本轮已在测试工程中通过“手册语料普查 + 误杀集/必拦集”建立回归框架；后续可基于报告逐步补齐 parser 或制定语法改写建议。
- **驱动识别范围**：当前通过 `com.yashandb.jdbc.` 前缀判断“Oracle 兼容非 Oracle JDBC”。若未来驱动包名变化，需要同步更新该判定逻辑。

