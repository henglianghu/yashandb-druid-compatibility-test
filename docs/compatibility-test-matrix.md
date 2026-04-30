# Druid + YashanDB 兼容性测试矩阵

## 1. 测试范围与验收目标

- 目标：验证 Druid 在真实应用场景下对 YashanDB 的兼容性。
- 语法边界：仅测试 YashanDB 已支持的 SQL 语法；不以 Oracle 100% 兼容为本轮验收目标。
- 核心维度：连接池、基础 SQL 行为、Stat 监控、Wall 安全、韧性恢复、Druid 适配改造点。

## 2. 环境基线

- 应用：`yashandb-druid-compatibility-test`
- 端口：`18080`
- Druid 监控地址：`http://localhost:18080/druid/index.html`
- 健康检查接口：`GET /api/ping`
- JDBC URL 格式：`jdbc:yasdb://...`
- Java/Maven 基线：`java -version` 与 `mvn -v` 均为 JDK 17

## 3. 覆盖矩阵（6 大块）

| 模块 | 测试重点 | 自动化程度 | 当前状态 | 证据要求 |
|---|---|---|---|---|
| 1. 连接池基础能力 | 借还连接、校验连接、超时行为 | 部分可自动化 | TODO | 日志 + 接口响应 |
| 2. 基础 SQL 能力 | 基于 YashanDB 语法的 DDL/DML/事务 | 可自动化 | TODO | 接口响应 + 数据库查询 |
| 3. Druid Stat 监控 | SQL 统计、URI 统计、慢 SQL 可见性 | 部分可自动化 | TODO | `/druid` 截图 + 计数数据 |
| 4. Wall 安全能力 | 正常 SQL 放行、注入拦截、误杀检查 | 部分可自动化 | TODO | Wall 日志 + 拦截样例 |
| 5. 韧性与恢复能力 | 数据库短时故障恢复、异常路径 | 部分可自动化 | TODO | 恢复日志 + 重试证据 |
| 6. 适配改造点验证 | URL->driver/dbType 推断、initCheck 路径 | 可自动化 | TODO | `/api/druid/infer` + 启动日志 |

> 自动化程度说明：  
> `可自动化` = 当前项目可完整自动执行。  
> `部分可自动化` = 需额外脚本、环境控制或人工观察配合。

## 4. 快速冒烟（可直接自动执行）

在 PowerShell 执行：

```powershell
$base = "http://localhost:18080"
Invoke-RestMethod "$base/api/ping" -Method GET
Invoke-RestMethod "$base/api/db/meta" -Method GET
Invoke-RestMethod "$base/api/druid/infer" -Method GET
Invoke-RestMethod "$base/api/db/init" -Method POST
Invoke-RestMethod "$base/api/db/insert?id=1&name=aaa" -Method POST
Invoke-RestMethod "$base/api/db/list" -Method GET
Invoke-RestMethod "$base/api/db/update?id=1&name=bbb" -Method PUT
Invoke-RestMethod "$base/api/db/list" -Method GET
Invoke-RestMethod "$base/api/db/delete?id=1" -Method DELETE
Invoke-RestMethod "$base/api/db/list" -Method GET
```

预期结果：

- 不出现 HTTP 5xx
- `insert`/`update`/`delete` 在目标数据存在时返回 `rows = 1`
- `druid/infer` 显示：
  - `JdbcUtils.getDriverClassName(url) = com.yashandb.jdbc.Driver`
  - `JdbcUtils.getDbType(url,null) = oracle`

## 5. 详细测试用例

### 5.1 模块1：连接池基础能力

| 用例ID | 用例名称 | 执行步骤 | 预期结果 |
|---|---|---|---|
| P-01 | 校验查询成功 | 多次调用 `/api/db/select1` | 全部成功，无连接损坏 |
| P-02 | 空闲后可用 | 等待超过驱逐间隔后再查询 | 空闲后首个请求仍成功 |
| P-03 | 并发压力 | 并发调用多个 API | 无死锁，超时行为符合配置 |

### 5.2 模块2：基础 SQL 能力（仅 YashanDB 语法）

| 用例ID | 用例名称 | 执行步骤 | 预期结果 |
|---|---|---|---|
| S-01 | 建表 | `POST /api/db/init` | 表存在，或重复执行保持幂等成功 |
| S-02 | 插入+查询 | 先插入再查询列表 | 数据正确可见 |
| S-03 | 更新+查询 | 更新后再查询列表 | 目标记录更新成功 |
| S-04 | 删除+查询 | 删除后再查询列表 | 目标记录消失 |
| S-05 | 重复主键 | 同一个 id 连续插入两次 | 返回约束冲突错误 |

### 5.3 模块3：Stat 监控能力

| 用例ID | 用例名称 | 执行步骤 | 预期结果 |
|---|---|---|---|
| M-01 | SQL 监控可见 | 执行 CRUD 20 次以上，打开 `/druid` | SQL 监控显示语句与次数 |
| M-02 | URI 监控可见 | 调用多个接口 | URI 监控有命中数据 |
| M-03 | 慢 SQL 采集 | 调低阈值并执行慢查询 | 慢 SQL 在监控/日志可见 |

### 5.4 模块4：Wall 安全能力

| 用例ID | 用例名称 | 执行步骤 | 预期结果 |
|---|---|---|---|
| W-01 | 正常 SQL 放行 | 执行标准 CRUD | 全部放行 |
| W-02 | 注入拦截 | 发送 `' OR '1'='1` 等注入样例 | 被 Wall 拦截（或符合显式策略） |
| W-03 | 误杀检查 | 执行合法 YashanDB SQL 集合 | 不应出现异常拦截 |

### 5.5 模块5：韧性与恢复能力

| 用例ID | 用例名称 | 执行步骤 | 预期结果 |
|---|---|---|---|
| R-01 | 数据库短时中断 | 短暂停库后恢复 | 应用可恢复，后续查询成功 |
| R-02 | 异常 SQL 路径 | 执行故意错误 SQL | 返回错误且连接池仍健康 |
| R-03 | 应用重启恢复 | 重启服务后重跑冒烟 | 冒烟用例全部通过 |

### 5.6 模块6：Druid 适配改造点

| 用例ID | 用例名称 | 执行步骤 | 预期结果 |
|---|---|---|---|
| A-01 | Driver 推断 | 调用 `/api/druid/infer` | 推断为 `com.yashandb.jdbc.Driver` |
| A-02 | DbType 推断 | 调用 `/api/druid/infer` | 推断为 `oracle` |
| A-03 | initCheck 兼容路径 | 使用 YashanDB 驱动启动应用 | 无 `not support oracle driver x.x` 异常 |

## 6. 测试执行记录模板

每轮测试建议使用如下模板记录：

```text
测试轮次：YYYY-MM-DD / build 或 git commit id
环境信息：主机、数据库版本、JDBC 版本、JDK、Maven
执行范围：本轮执行的模块与用例

[用例结果]
- 用例ID：
- 结果：PASS / FAIL / BLOCKED
- 实际表现：
- 证据：截图路径 / 日志路径
- 备注：
```

## 7. 发布门禁建议

- 必须通过：`S-01..S-04`、`A-01..A-03`、`M-01`
- 高优先级：`W-01`、`W-02`、`R-02`
- 社区合入前建议：6 大块全部完成，并附测试证据包（日志、截图、执行记录）。
