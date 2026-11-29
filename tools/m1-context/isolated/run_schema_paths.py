#!/usr/bin/env python3
"""在本地隔离 PostgreSQL 上验证两条 schema 路径：全新空库、旧 schema 升级。

为什么单独一个脚本：`create table if not exists` 对已存在的表是空操作，
所以「跑了 migration」不等于「schema 达标」。旧库里缺的列不会因为重跑迁移出现。
本脚本就是把这两件事分开验，并证明迁移在旧库上真的能收敛、收敛不了会阻断。

三条路径：
  A 全新空库     ：stub → 全部 migration → 期望 SCHEMA_TARGET_OK、preflight 无差异
  B 旧 schema    ：stub → 9 个基础 migration → 旧四表 fixture → 审批链迁移
                   → 期望 REPAIR 补列/回填、SCHEMA_TARGET_OK、preflight 无差异
  C 旧 schema 不可收敛：B 的变体，目标列无默认值却存在 NULL
                   → 期望 SCHEMA_REPAIR_BLOCKED（fail-closed，不静默通过）

用法：
  PG_BIN=<pgsql/bin> python tools/m1-context/isolated/run_schema_paths.py
  PG_BIN=... python .../run_schema_paths.py --keep    # 保留临时库供人工查看

产出：isolated/evidence/schema-paths-<yyyymmdd>.json
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
MIGRATIONS = REPO / "supabase" / "migrations"
EVIDENCE = HERE / "evidence"

PG_BIN: Path | None = None
PORT = 55432
DB_FRESH = "checkd_path_fresh"
DB_OLD = "checkd_path_old"
DB_BAD = "checkd_path_bad"


def psql_bin() -> Path:
    return PG_BIN / ("psql.exe" if os.name == "nt" else "psql")


def run(db: str, *, files: list[Path] | None = None, sql: str | None = None,
        stop_on_error: bool = True) -> subprocess.CompletedProcess:
    cmd = [str(psql_bin()), "-h", "127.0.0.1", "-p", str(PORT), "-U", "postgres", "-d", db, "-q"]
    if stop_on_error:
        cmd += ["-v", "ON_ERROR_STOP=1"]
    if files:
        for f in files:
            cmd += ["-f", str(f)]
    else:
        cmd += ["-c", sql or "select 1"]
    return subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")


def recreate(db: str) -> None:
    run("postgres", sql=f'drop database if exists "{db}"', stop_on_error=False)
    r = run("postgres", sql=f'create database "{db}"')
    if r.returncode != 0:
        sys.exit(f"建库失败 {db}: {r.stderr[:300]}")


def base_migrations() -> list[Path]:
    """审批链之前的全部既有迁移（按文件名排序）。"""
    out = []
    for f in sorted(MIGRATIONS.glob("*.sql")):
        if "approval_chain" in f.name:
            continue
        out.append(f)
    return out


def approval_migration() -> Path:
    hits = sorted(MIGRATIONS.glob("*approval_chain*.sql"))
    if not hits:
        sys.exit("找不到审批链迁移文件（*approval_chain*.sql）")
    return hits[0]


def preflight(db: str) -> tuple[int, str]:
    """返回 (差异行数, 原文)。只数 A_/B_/C_ 开头的明细行，不数表头和 (N rows)。"""
    r = run(db, files=[HERE / "preflight_schema_drift.sql"], stop_on_error=False)
    text = (r.stdout or "") + (r.stderr or "")
    lines = [ln for ln in text.splitlines() if re.match(r"^[ABC]_[A-Z_]+", ln.strip())]
    return len(lines), text


def main() -> None:
    global PG_BIN, PORT
    ap = argparse.ArgumentParser()
    ap.add_argument("--pg-bin", default=os.environ.get("PG_BIN"))
    ap.add_argument("--port", type=int, default=55432)
    ap.add_argument("--keep", action="store_true", help="跑完不删临时库")
    args = ap.parse_args()
    PORT = args.port
    if not args.pg_bin:
        sys.exit("需要 --pg-bin 或环境变量 PG_BIN 指向 PostgreSQL 的 bin 目录")
    PG_BIN = Path(args.pg_bin).expanduser()
    if not psql_bin().exists():
        sys.exit(f"找不到 psql：{psql_bin()}")

    stub = HERE / "00_supabase_stub.sql"
    old_fixture = HERE / "10_old_schema_fixture.sql"
    appr = approval_migration()
    base = base_migrations()
    results: list[dict] = []

    # ---------- A 全新空库 ----------
    recreate(DB_FRESH)
    r = run(DB_FRESH, files=[stub] + base + [appr])
    ok_a = r.returncode == 0 and "SCHEMA_TARGET_OK" in (r.stderr + r.stdout)
    diff_a, text_a = preflight(DB_FRESH) if ok_a else (-1, r.stderr[:4000])
    results.append({
        "path": "A_fresh_empty_db",
        "expect": "全部 migration 执行成功 + SCHEMA_TARGET_OK + preflight 零差异",
        "migrations": len(base) + 1,
        "rc": r.returncode,
        "schema_target_ok": "SCHEMA_TARGET_OK" in (r.stderr + r.stdout),
        "preflight_diff_lines": diff_a,
        "pass": ok_a and diff_a == 0,
        "log_tail": (r.stderr or r.stdout)[-1500:],
        "preflight_tail": text_a[-1500:],
    })

    # ---------- B 旧 schema 升级 ----------
    recreate(DB_OLD)
    r1 = run(DB_OLD, files=[stub] + base + [old_fixture])
    r2 = run(DB_OLD, files=[appr])
    log_b = (r2.stderr or "") + (r2.stdout or "")
    repaired = [ln.split("NOTICE:")[-1].strip() for ln in log_b.splitlines() if "REPAIR" in ln]
    ok_b = r1.returncode == 0 and r2.returncode == 0 and "SCHEMA_TARGET_OK" in log_b
    diff_b, text_b = preflight(DB_OLD) if ok_b else (-1, log_b[:4000])
    results.append({
        "path": "B_old_schema_upgrade",
        "expect": "迁移在旧表上补列/回填 + SCHEMA_TARGET_OK + preflight 零差异",
        "rc_prep": r1.returncode,
        "rc_migration": r2.returncode,
        "repairs": repaired,
        "schema_target_ok": "SCHEMA_TARGET_OK" in log_b,
        "preflight_diff_lines": diff_b,
        "pass": ok_b and diff_b == 0,
        "log_tail": log_b[-2000:],
        "preflight_tail": text_b[-1500:],
    })

    # ---------- C 不可收敛时 fail-closed ----------
    recreate(DB_BAD)
    r1 = run(DB_BAD, files=[stub] + base + [old_fixture])
    # 制造一个不可自动收敛的情形：目标列 not null 且无默认值，旧行却是 NULL
    rnull = run(DB_BAD, sql="alter table public.task_plan_versions alter column revision drop not null;"
                            " update public.task_plan_versions set revision = null;")
    r2 = run(DB_BAD, files=[appr], stop_on_error=True)
    log_c = (r2.stderr or "") + (r2.stdout or "")
    blocked = "SCHEMA_REPAIR_BLOCKED" in log_c
    results.append({
        "path": "C_old_schema_unconvergeable",
        "expect": "旧行在 not null 且无默认值的列上为 NULL → 抛 SCHEMA_REPAIR_BLOCKED，不静默通过",
        "rc_prep": r1.returncode,
        "rc_nullify": rnull.returncode,
        "rc_migration": r2.returncode,
        "blocked_with_message": blocked,
        "pass": blocked and r2.returncode != 0,
        "log_tail": log_c[-2000:],
    })

    if not args.keep:
        for db in (DB_FRESH, DB_OLD, DB_BAD):
            run("postgres", sql=f'drop database if exists "{db}"', stop_on_error=False)

    passed = sum(1 for x in results if x["pass"])
    EVIDENCE.mkdir(parents=True, exist_ok=True)
    out = EVIDENCE / f"schema-paths-{datetime.now(timezone.utc).strftime('%Y%m%d')}.json"
    out.write_text(json.dumps({
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "postgres": "local isolated instance",
        "migration_under_test": appr.name,
        "summary": f"{passed}/{len(results)} PASS",
        "results": results,
    }, ensure_ascii=False, indent=2), encoding="utf-8")

    for x in results:
        print(f"{'PASS' if x['pass'] else 'FAIL'}  {x['path']}")
        if not x["pass"]:
            print("      ", (x.get("log_tail") or "")[-600:].replace("\n", " | "))
    print(f"\n{passed}/{len(results)} PASS  证据：{out}")


if __name__ == "__main__":
    main()
