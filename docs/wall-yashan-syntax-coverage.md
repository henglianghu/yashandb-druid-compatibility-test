# YashanDB 全 SQL 语法 × Druid Wall：覆盖策略说明

## 1. 背景与目标

你们是 **Druid 兼容 YashanDB 的产品侧改造**，最终用户会用各自业务 SQL 访问数据库。因此回归目标更接近：

- 在 **`filter.wall.db-type: oracle`**（与当前 `JdbcUtils` 推断一致）的前提下，评估 **Druid Wall（Oracle SQL 解析链）** 对 **YashanDB《SQL参考手册》中出现的语句形态** 的反应：误杀、漏杀、或 Druid 侧解析异常等。

这与「把脱敏业务 SQL 追加进 `w03-legal-sql.txt`」不同：业务 SQL 由用户产生，**手册语料**才是产品侧可复现、可版本对齐的「语法全集来源」。

## 2. 为什么不能指望「一个 PASS 文件 = 手册 100% 语法」

- 手册中的示例大量依赖 **特定表/分区/权限/部署形态**（单机/集群等），在空库或测试库上 **执行失败是常态**，但这 **不等于 Wall 失败**。
- 部分片段是 **BNF/伪代码/不完整示例**，单独抽出后既可能无法执行，也可能触发 Druid Parser 与 YashanDB 的差异。
- **Wall 的判据与「SQL 是否在 YashanDB 执行成功」不是同一个维度**：  
  - **W-03**：关注 **`wallBlocked=false`（不误杀）**；允许 `success=false`。  
  - **W-04**：关注 **`wallBlocked=true`（必拦）**；与当前 `application.yml` 策略绑定。

因此「全语法覆盖」建议采用 **分层**：**门禁（小而稳）** + **手册语料普查（大而全、产出报告）**。

## 3. 门禁层（持续 CI 建议保留）

| 脚本 | 作用 |
|---|---|
| `scripts/auto/run-auto-tests-wall-regression.ps1` | W-03（精选清单）+ W-04（必拦） |
| `scripts/auto/wall/w03-legal-sql.txt` | 基础合法 SQL |
| `scripts/auto/wall/w03-yashan-syntax.txt` | 手册风格的复杂 **SELECT**（单行一条） |
| `scripts/auto/wall/w04-wall-must-block.txt` | 必拦模板（如 DROP） |

## 4. 手册语料层（对齐《SQL参考手册》全文）

### 4.1 抽取：`scripts/tools/extract-yashan-manual-sql.ps1`

从手册根目录递归读取所有 `.md`，抽取 **Markdown 代码围栏** 中标记为 **` ```sql `** 或 **` ```plsql `** 的代码块（与手册正文常见写法一致），去重后写入：

`scripts/auto/wall/generated/manual-sql-corpus.txt`

**注意**：该目录已加入 `.gitignore`，语料与普查 CSV 通常 **不提交仓库**（体积大、且依赖本机手册路径）。

**指定手册路径（任选其一）**：

- 参数：`-ManualRoot <SQL参考手册根目录>`
- 环境变量：`YASHANDB_SQL_MANUAL_ROOT`

示例（在 PowerShell 中）：

```powershell
Set-Location E:\code\open_project\yashandb-druid-compatibility-test
$env:YASHANDB_SQL_MANUAL_ROOT = 'D:\MySpace\YaShanDB\用户手册\SQL参考手册'
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\tools\extract-yashan-manual-sql.ps1
```

可调参数：`-MaxBlocks`、`-MaxSqlChars`、`-MinSqlChars`、`-OutFile`。

### 4.2 普查：`scripts/tools/survey-wall-sql-corpus.ps1`

对语料文件 **逐行** 调用 `POST /api/db/sql/execute`，输出 **CSV 报告**（默认写到 `scripts/auto/wall/generated/wall-survey-*.csv`），并打印汇总：

- 执行条数  
- `wallBlocked=true` 总数  
- **`SELECT`/`WITH`/`VALUES` 形态** 且 `wallBlocked=true` 的数量（优先人工复核「疑似误杀」）

常用参数：

- `-SqlFile`：自定义语料路径（默认使用 `generated/manual-sql-corpus.txt`）
- `-MaxLines`：只跑前 N 条（试跑）
- `-FailIfSelectLikeWallBlocked`：若存在「SELECT 类被拦截」则 **exit 1**（可选门禁，默认关闭）

示例：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\tools\survey-wall-sql-corpus.ps1 -MaxLines 200
```

## 5. 与「全语法覆盖」的关系（建议验收口径）

- **语法形态覆盖**：以 `manual-sql-corpus.txt` 的 **去重块数量** 与手册章节分布作为统计维度（可在普查 CSV 上按来源文件再加工）。
- **Wall 兼容性**：优先跟踪 **`SELECT`/`WITH` 类误杀（`wallBlocked=true`）** 清单；DDL/DCL 被拦截可能属于策略预期，应单独分类，不应与「读查询误杀」混为一谈。
- **执行兼容性**：由 YashanDB 执行错误（`success=false`）单独统计；必要时再引入「仅 Parser、不落地」的测试通道（若未来扩展接口）。

## 6. 推荐工作流（发版前）

1. 更新/对齐本机《SQL参考手册》目录。  
2. 运行 `extract-yashan-manual-sql.ps1` 生成 `manual-sql-corpus.txt`。  
3. 运行 `survey-wall-sql-corpus.ps1`（全量或抽样 `-MaxLines`），保留 CSV 作为发版附件。  
4. 对 **`selectLike=1` 且 `wallBlocked=1`** 的条目做人工判定：误杀则反馈 Druid 规则/解析；非误杀则把手册片段标注为「不适合作为 W-03 期望」。
