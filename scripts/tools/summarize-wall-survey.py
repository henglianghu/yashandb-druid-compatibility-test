#!/usr/bin/env python3
# -*- coding: utf-8 -*-

from __future__ import annotations

import argparse
import csv
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, List, Dict, Tuple


@dataclass(frozen=True)
class Row:
    lineIndex: int
    selectLike: int
    wallBlocked: int
    success: int
    exceptionClass: str
    sqlPrefix: str
    exceptionMessage: str


def read_csv(path: Path) -> List[Row]:
    out: List[Row] = []
    with path.open("r", encoding="utf-8", newline="") as f:
        rd = csv.DictReader(f)
        for r in rd:
            out.append(
                Row(
                    lineIndex=int(r.get("lineIndex") or "0"),
                    selectLike=int(r.get("selectLike") or "0"),
                    wallBlocked=int(r.get("wallBlocked") or "0"),
                    success=int(r.get("success") or "0"),
                    exceptionClass=(r.get("exceptionClass") or ""),
                    sqlPrefix=(r.get("sqlPrefix") or ""),
                    exceptionMessage=(r.get("exceptionMessage") or ""),
                )
            )
    return out


def is_sql_injection_violation(msg: str) -> bool:
    return "sql injection violation" in (msg or "").lower()


def pick_reason_category(sql: str, msg: str) -> str:
    s = (sql or "").strip()
    m = (msg or "").lower()

    if re.search(r"\bpartition\b.*\bslice\b", s, flags=re.I):
        return "分区/切片：PARTITION ... SLICE"
    if re.search(r"\bas\s+of\s+timestamp\b", s, flags=re.I):
        return "Flashback：AS OF TIMESTAMP"
    if re.search(r"\b(intersect|minus)\s+all\b", s, flags=re.I):
        return "集合运算：INTERSECT ALL / MINUS ALL"
    if re.search(r"\bfetch\s+first\b", s, flags=re.I) or re.search(r"\boffset\b.*\brow\b", s, flags=re.I):
        return "分页：FETCH FIRST / OFFSET ... ROW(S)"
    if re.search(r"\bb'[^']*'", s, flags=re.I) or re.search(r"\b(bin_to_num|bit_length|bin)\b", s, flags=re.I):
        return "字面量/函数：bit literal、BIN/BIT_LENGTH/BIN_TO_NUM"
    if re.search(r"\bdate_(add|sub)\b", s, flags=re.I):
        return "函数：DATE_ADD / DATE_SUB"
    if re.search(r"\bgroup_concat\b.*\bseparator\b", s, flags=re.I):
        return "聚合：GROUP_CONCAT ... SEPARATOR"

    if is_sql_injection_violation(m):
        return "其他（Oracle Parser 语法不兼容 → Wall 以解析失败拦截）"

    return "其他"


def oracle_support_label(sql: str) -> str:
    """
    Heuristic oracle-support classifier for leadership reporting.
    Returns one of: 是 / 否 / 部分（需改写） / 未知
    """
    s = (sql or "").strip()
    su = s.upper()

    # PostgreSQL / extensions
    if re.search(r"\bPGR_", su):
        return "否"
    if re.search(r"\bAGE\s*\(", su):
        return "否"
    if re.search(r"\bARRAY_", su) or re.search(r"\bSTRING_TO_ARRAY\b", su):
        return "否"

    # MySQL-like / non-Oracle
    if re.search(r"\bDATE_(ADD|SUB)\b", su):
        return "否"
    if re.search(r"\bGROUP_CONCAT\b", su) or re.search(r"\bSEPARATOR\b", su):
        return "否"
    if re.search(r"\bb'[^']*'", s, flags=re.I):  # bit literal
        return "否"

    # Set operators with ALL variants (non-Oracle syntax)
    if re.search(r"\b(INTERSECT|MINUS)\s+ALL\b", su):
        return "否"

    # Flashback exists in Oracle, but literal formats vary
    if re.search(r"\bAS\s+OF\s+TIMESTAMP\b", su):
        return "部分（需改写）"

    # Oracle JSON / XML features (version-dependent)
    if re.search(r"\bJSON_TABLE\s*\(", su):
        return "是"
    if re.search(r"\bJSON_QUERY\s*\(", su) or re.search(r"\bJSON_SERIALIZE\s*\(", su):
        return "是"
    if re.search(r"\bXMLPARSE\s*\(", su) or re.search(r"\bXMLEXTRACT\s*\(", su):
        return "是"
    if re.search(r"\bEXISTSNODE\s*\(", su):
        return "是"

    # Analytic functions / aggregations (Oracle-supported, some options are version-dependent)
    if re.search(r"\b(LAG|LEAD)\s*\([^)]*IGNORE\s+NULLS", su):
        return "是"
    if re.search(r"\bLISTAGG\s*\(", su):
        return "是"
    if re.search(r"\bREVERSE\s*\(", su):
        return "是"

    # Oracle 21c+ conversion error handling
    if re.search(r"\bON\s+CONVERSION\s+ERROR\b", su) and re.search(r"\b(DEFAULT|RETURNING)\b", su):
        return "是"

    # Pagination exists in Oracle, but ROW vs ROWS and syntax details matter
    if re.search(r"\bFETCH\s+FIRST\b", su) or re.search(r"\bOFFSET\b", su):
        if re.search(r"\bFETCH\s+FIRST\s+\d+\s+ROW\s+ONLY\b", su):
            return "部分（需改写）"
        if re.search(r"\bOFFSET\s+\d+\s+ROW\b", su):
            return "部分（需改写）"
        return "未知"

    # Oracle has PARTITION, but "SLICE" is not Oracle
    if re.search(r"\bPARTITION\b.*\bSLICE\b", su):
        return "否"

    return "未知"


def reason_analysis(sql: str, exception_msg: str) -> str:
    s = (sql or "").strip()
    su = s.upper()

    if re.search(r"\bPGR_", su):
        return "PostgreSQL/pgRouting(PostGIS) 生态函数 + 片段式语法（常见于 PL/pgSQL 示例），不属于 Oracle 方言范围。"
    if re.search(r"\bAGE\s*\(", su):
        return "PostgreSQL 风格函数 `AGE()`（Oracle 无此内置函数）。"
    if re.search(r"\bARRAY_", su) or re.search(r"\bSTRING_TO_ARRAY\b", su):
        return "PostgreSQL 风格数组/字符串转数组函数（Oracle SQL 不支持该函数族）。"
    if re.search(r"\bb'[^']*'", s, flags=re.I):
        return "bit literal 形态（常见于 MySQL/部分数据库），Oracle 不支持 `b'...'` 这种字面量。"
    if re.search(r"\bDATE_(ADD|SUB)\b", su):
        return "MySQL 风格日期函数 `DATE_ADD/DATE_SUB`，Oracle 不支持该函数名（Oracle 通常用 `ADD_MONTHS`、`+ INTERVAL` 等）。"
    if re.search(r"\bGROUP_CONCAT\b", su) or re.search(r"\bSEPARATOR\b", su):
        return "MySQL 风格聚合 `GROUP_CONCAT ... SEPARATOR`，Oracle 不支持（Oracle 对应能力通常是 `LISTAGG`）。"
    if re.search(r"\b(INTERSECT|MINUS)\s+ALL\b", su):
        return "`INTERSECT ALL` / `MINUS ALL` 语法不属于 Oracle 标准集合运算写法（Oracle 通常不带 ALL）。"
    if re.search(r"\bAS\s+OF\s+TIMESTAMP\b", su):
        return "Oracle 支持 Flashback `AS OF TIMESTAMP`，但该语句使用的时间戳字面量/写法与 Oracle 解析器不兼容，需按 Oracle 写法改写后再评估。"
    if re.search(r"\bFETCH\s+FIRST\b", su) or re.search(r"\bOFFSET\b", su):
        return "Oracle 支持 `FETCH FIRST ... ROWS ONLY` / `OFFSET ... ROWS FETCH ...`，但该语句使用 `ROW`（非 `ROWS`）或写法细节不符合 Oracle，需要改写后再评估。"
    if re.search(r"\bPARTITION\b.*\bSLICE\b", su):
        return "包含 `SLICE` 语法（Oracle 不支持），更偏向 Yashan/其他数据库的分区切片扩展或文档示例。"

    # Oracle-supported feature sets, likely parser coverage gap
    if re.search(r"\bJSON_TABLE\s*\(", su) or re.search(r"\bJSON_QUERY\s*\(", su) or re.search(r"\bJSON_SERIALIZE\s*\(", su):
        return "Oracle 支持 JSON 相关语法（版本相关，例如 12c+ / 19c+）。当前被拦截更像是 Druid Oracle Parser 对该语法覆盖不足或版本差异导致的解析失败。"
    if re.search(r"\bXMLPARSE\s*\(", su) or re.search(r"\bXMLEXTRACT\s*\(", su) or re.search(r"\bEXISTSNODE\s*\(", su):
        return "Oracle 支持 XML 相关函数/语法（部分函数在新版本已弃用）。当前被拦截更像是 Druid Oracle Parser 语法覆盖不足导致的解析失败。"
    if re.search(r"\b(LAG|LEAD)\s*\([^)]*IGNORE\s+NULLS", su):
        return "Oracle 支持分析函数 `LAG/LEAD ... IGNORE NULLS`（版本相关）。当前被拦截更像是 Druid Oracle Parser 解析能力不足。"
    if re.search(r"\bLISTAGG\s*\(", su):
        return "Oracle 支持 `LISTAGG`（`DISTINCT` 等选项可能与版本有关）。当前被拦截更像是 Druid Oracle Parser 对相关语法支持不完整。"
    if re.search(r"\bREVERSE\s*\(", su):
        return "Oracle 支持 `REVERSE()`。当前被拦截更像是 Druid Oracle Parser 对函数识别/解析链路不足。"
    if re.search(r"\bON\s+CONVERSION\s+ERROR\b", su):
        return "Oracle 在较新版本支持 `DEFAULT ... ON CONVERSION ERROR` 等转换容错语法。当前被拦截更像是 Druid Oracle Parser 未覆盖该新语法。"

    msg = (exception_msg or "").strip()
    m = re.search(r"token\\s+([A-Z0-9_]+)", msg)
    if m:
        return f"Druid Wall (Oracle Parser) 解析失败（token={m.group(1)}）。需结合手册章节确认该语法是否属于 YashanDB 的 Oracle 兼容范围，或为非目标方言语料。"
    return "Druid Wall (Oracle Parser) 解析失败。需人工确认该语句是否属于 YashanDB 的 Oracle 兼容范围，或为非目标方言语料。"


def whitelist_feasibility(sql: str, oracle_support: str) -> str:
    # Most of these 75 are syntax errors in Oracle Parser. Whitelist is hard by pure config.
    if oracle_support == "否":
        return "不建议（Out-of-scope 语料建议过滤；配置层白名单也难稳定命中）"
    if oracle_support.startswith("部分"):
        return "不建议（应先改写为 Oracle 语法；当前写法在 Oracle Parser 下无法参数化，白名单难命中）"
    return "不建议（该类为 Oracle Parser 解析失败拦截；单靠配置白名单通常无法放行，除非改造 Druid 白名单策略）"


def top_k(items: Iterable[Tuple[str, int]], k: int) -> List[Tuple[str, int]]:
    return sorted(items, key=lambda x: (-x[1], x[0]))[:k]


def md_escape(s: str) -> str:
    return (s or "").replace("|", "\\|")


def render_markdown(
    csv_path: Path,
    all_rows: List[Row],
    select_blocked: List[Row],
    examples_per_cat: int,
    max_sql_len: int,
    max_msg_len: int,
    include_full_analysis: bool = False,
) -> str:
    total = len(all_rows)
    blocked = sum(1 for r in all_rows if r.wallBlocked == 1)
    success = sum(1 for r in all_rows if r.success == 1)
    sel_cnt = sum(1 for r in all_rows if r.selectLike == 1)
    sel_blocked_cnt = len(select_blocked)
    sel_blocked_injection = sum(1 for r in select_blocked if is_sql_injection_violation(r.exceptionMessage))

    cats: Dict[str, List[Row]] = {}
    for r in select_blocked:
        c = pick_reason_category(r.sqlPrefix, r.exceptionMessage)
        cats.setdefault(c, []).append(r)

    token_counts: Dict[str, int] = {}
    for r in select_blocked:
        msg = r.exceptionMessage or ""
        m = re.search(r"token\\s+([A-Z0-9_]+)", msg)
        key = m.group(1) if m else (msg.split(",")[0].strip()[:60] or "UNKNOWN")
        token_counts[key] = token_counts.get(key, 0) + 1

    # Stable ordering: by count desc, then name
    cat_items = sorted(((k, len(v)) for k, v in cats.items()), key=lambda x: (-x[1], x[0]))

    lines: List[str] = []
    lines.append("# Wall 手册语料普查报告（YashanDB SQL × Druid Wall）")
    lines.append("")
    lines.append("## 1. 输入与结论摘要")
    lines.append("")
    lines.append(f"- CSV：`{csv_path.as_posix()}`")
    lines.append(f"- SQL 总条数：**{total}**")
    lines.append(f"- Wall 拦截（wallBlocked=1）：**{blocked}**")
    lines.append(f"- 执行成功（success=1）：**{success}**（执行失败不等于 Wall 失败）")
    lines.append(f"- SELECT-like 条数（selectLike=1）：**{sel_cnt}**")
    lines.append(f"- **SELECT-like 且被 Wall 拦截：{sel_blocked_cnt}**（本报告重点）")
    lines.append(f"- 其中异常信息包含 `sql injection violation`：**{sel_blocked_injection}**（多为 Oracle Parser 解析失败导致的拦截）")
    lines.append("")
    lines.append("## 2. SELECT-like 被拦截的分组统计（按语法特征/疑似原因）")
    lines.append("")
    lines.append("| 分组 | 数量 | 说明 |")
    lines.append("|---|---:|---|")
    for name, cnt in cat_items:
        hint = "Oracle Parser 不支持/语法差异 → Wall 解析失败拦截" if "Oracle Parser" in name or "语法不兼容" in name else "见下方样例"
        lines.append(f"| {md_escape(name)} | {cnt} | {hint} |")
    lines.append("")
    lines.append("## 3. 典型样例（每组最多展示若干条）")
    lines.append("")
    sample_group_idx = 0
    for name, _cnt in cat_items:
        group = cats.get(name) or []
        if not group:
            continue
        sample_group_idx += 1
        lines.append(f"### 3.{sample_group_idx} {name}")
        lines.append("")
        lines.append("| lineIndex | SQL（截断） | Wall/Parser 异常（截断） |")
        lines.append("|---:|---|---|")
        for r in group[:examples_per_cat]:
            sql = (r.sqlPrefix or "").strip()
            msg = (r.exceptionMessage or "").strip()
            if len(sql) > max_sql_len:
                sql = sql[: max_sql_len - 3] + "..."
            if len(msg) > max_msg_len:
                msg = msg[: max_msg_len - 3] + "..."
            lines.append(f"| {r.lineIndex} | `{md_escape(sql)}` | `{md_escape(msg)}` |")
        lines.append("")

    if include_full_analysis:
        lines.append("## 4. 75 条（SELECT-like 且 wallBlocked）逐条分析表（可汇报版）")
        lines.append("")
        lines.append("口径说明：")
        lines.append("")
        lines.append("- **Oracle 是否支持**：按 Oracle 方言判断（`是/否/部分（需改写）/未知`）。这里基于语法特征做快速归类，个别语句仍需人工复核。")
        lines.append("- **原因分析**：若 Oracle 不支持，指出常见来源（PostgreSQL/MySQL/扩展语法/文档碎片等）。若为“部分（需改写）”，说明建议改写点。")
        lines.append("- **是否可用白名单放行**：基于 Druid Wall 的实现特性（白名单依赖可参数化 mergedSql 命中）。本批 75 条均为 Oracle Parser 解析失败拦截，因此多数情况下**单靠配置白名单难以放行**。")
        lines.append("")

        full_group_idx = 0
        for name, _cnt in cat_items:
            group = cats.get(name) or []
            if not group:
                continue
            full_group_idx += 1
            lines.append(f"### 4.{full_group_idx} 分组：{name}")
            lines.append("")
            lines.append("| lineIndex | SQL（截断） | Wall/Parser 异常（截断） | Oracle 是否支持 | 原因分析 | 是否可用白名单放行 |")
            lines.append("|---:|---|---|---|---|---|")
            for r in group:
                sql0 = (r.sqlPrefix or "").strip()
                msg0 = (r.exceptionMessage or "").strip()
                sql_disp = sql0 if len(sql0) <= max_sql_len else (sql0[: max_sql_len - 3] + "...")
                msg_disp = msg0 if len(msg0) <= max_msg_len else (msg0[: max_msg_len - 3] + "...")

                ora = oracle_support_label(sql0)
                reason = reason_analysis(sql0, msg0)
                wl = whitelist_feasibility(sql0, ora)

                lines.append(
                    f"| {r.lineIndex} | `{md_escape(sql_disp)}` | `{md_escape(msg_disp)}` | {md_escape(ora)} | {md_escape(reason)} | {md_escape(wl)} |"
                )
            lines.append("")

    lines.append("## 5. Parser 失败特征（token 统计 Top 15）")
    lines.append("")
    lines.append("| token/特征 | 次数 |")
    lines.append("|---|---:|")
    for k, v in top_k(token_counts.items(), 15):
        lines.append(f"| `{md_escape(k)}` | {v} |")
    lines.append("")
    lines.append("## 6. 建议后续动作（兼容层视角）")
    lines.append("")
    lines.append("- **优先级 P0**：逐条复核本报告的 `SELECT-like 且 wallBlocked` 清单。若确认是合法 YashanDB 查询形态，则应作为 Druid Wall/Parser 的兼容性缺口跟踪。")
    lines.append("- **优先级 P1**：对“Yashan 扩展语法/函数/字面量”建立小型最小复现集，沉淀为 `W-03` 的精选门禁用例（避免只靠全量普查）。")
    lines.append("- **优先级 P2**：对 DDL/DCL/系统管理语句的拦截应单独分类：多数属于策略预期，不应与读查询误杀混在一个 KPI。")
    lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def main() -> int:
    ap = argparse.ArgumentParser(description="Summarize Wall survey CSV for selectLike & wallBlocked.")
    ap.add_argument("--csv", required=True, help="Path to wall-survey-*.csv")
    ap.add_argument("--out", default="", help="Write markdown to a file (UTF-8). If empty, print to stdout.")
    ap.add_argument("--examples-per-cat", type=int, default=5)
    ap.add_argument("--max-sql-len", type=int, default=220)
    ap.add_argument("--max-msg-len", type=int, default=260)
    ap.add_argument("--full-analysis", action="store_true", help="Include the full 75-row analysis table.")
    args = ap.parse_args()

    csv_path = Path(args.csv)
    rows = read_csv(csv_path)
    select_blocked = [r for r in rows if r.selectLike == 1 and r.wallBlocked == 1]

    md = render_markdown(
        csv_path=csv_path,
        all_rows=rows,
        select_blocked=select_blocked,
        examples_per_cat=max(1, args.examples_per_cat),
        max_sql_len=max(60, args.max_sql_len),
        max_msg_len=max(80, args.max_msg_len),
        include_full_analysis=bool(args.full_analysis),
    )
    if args.out:
        out_path = Path(args.out)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(md, encoding="utf-8")
    else:
        print(md)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

