#!/usr/bin/env python3
"""正反向往返验证：全量前滚 → 倒序回滚 → 断言对象已清 → 再前滚。

为什么值得单独跑：回滚脚本最容易「写得像能跑」——drop 顺序、外键、函数重载，
任何一处不对都是真出事时才发现。前滚后能跑通不代表能干净退回。

用法：
  PG_BIN=<pgsql/bin> python tools/m1-context/isolated/run_rollback_roundtrip.py
  PG_BIN=... python .../run_rollback_roundtrip.py --keep

产出：isolated/evidence/rollback-roundtrip-<yyyymmdd>.json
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
ROLLBACK = MIGRATIONS / "rollback"
EVIDENCE = HERE / "evidence"
DB = "checkd_roundtrip"

# 回滚后必须消失的对象（11 个函数 + 6 张表）
FUNCS = ("append_behavior_event", "list_behavior_events", "checkd_context_snapshot",
         "upsert_preference_profile", "get_preference_profile",
         "create_plan_proposal", "request_plan_approval", "bind_plan_approval_token",
         "get_plan_approval_preview", "apply_approved_plan", "reject_plan_proposal")
TABLES = ("behavior_events", "preference_profiles", "agent_plan_proposals",
          "agent_plan_approvals", "task_plan_versions", "task_time_blocks")

PG_BIN: Path | None = None
PORT = 55432


def psql_bin() -> Path:
    return PG_BIN / ("psql.exe" if os.name == "nt" else "psql")


def run(db: str, files: list[Path] | None = None, sql: str | None = None,
        stop: bool = True, tuples: bool = False) -> subprocess.CompletedProcess:
    cmd = [str(psql_bin()), "-h", "127.0.0.1", "-p", str(PORT), "-U", "postgres", "-d", db, "-q"]
    if tuples:
        cmd += ["-tA"]
    if stop:
        cmd += ["-v", "ON_ERROR_STOP=1"]
    if files:
        for f in files:
            cmd += ["-f", str(f)]
    else:
        cmd += ["-c", sql or "select 1"]
    return subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")


def scalar(db: str, sql: str) -> str:
    r = run(db, sql=sql, tuples=True)
    return (r.stdout or "").strip()


def main() -> None:
    global PG_BIN, PORT
    ap = argparse.ArgumentParser()
    ap.add_argument("--pg-bin", default=os.environ.get("PG_BIN"))
    ap.add_argument("--port", type=int, default=55432)
    ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    PORT = a.port
    if not a.pg_bin:
        sys.exit("需要 --pg-bin 或 PG_BIN")
    PG_BIN = Path(a.pg_bin).expanduser()
    if not psql_bin().exists():
        sys.exit(f"找不到 psql：{psql_bin()}")

    run("postgres", sql=f'drop database if exists "{DB}"', stop=False)
    r = run("postgres", sql=f'create database "{DB}"')
    if r.returncode != 0:
        sys.exit(f"建库失败：{r.stderr[:300]}")

    fwd = sorted(MIGRATIONS.glob("*.sql"))
    rb = {
        "preference_profiles": ROLLBACK / "202611260003_stage04_preference_profiles_rollback.sql",
        "context_snapshot": ROLLBACK / "202611260002_stage04_context_snapshot_rollback.sql",
        "behavior_events": ROLLBACK / "202611260001_stage04_behavior_events_rollback.sql",
        "approval_chain": ROLLBACK / "202611230003_approval_chain_v1_rollback.sql",
    }
    for p in rb.values():
        if not p.exists():
            sys.exit(f"缺回滚脚本：{p}")

    steps: list[dict] = []

    # 1 前滚
    r1 = run(DB, files=[HERE / "00_supabase_stub.sql"] + fwd)
    steps.append({"step": "1_forward_all", "rc": r1.returncode,
                  "migrations": len(fwd), "pass": r1.returncode == 0,
                  "log": (r1.stderr or "")[-800:]})

    def count_objects() -> tuple[int, int]:
        f = scalar(DB, "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace "
                       "where n.nspname='public' and p.proname in (%s)"
                       % ",".join(f"'{x}'" for x in FUNCS))
        t = scalar(DB, "select count(*) from pg_tables where schemaname='public' and tablename in (%s)"
                       % ",".join(f"'{x}'" for x in TABLES))
        return int(f or 0), int(t or 0)

    f0, t0 = count_objects()
    steps.append({"step": "2_objects_after_forward", "functions": f0, "tables": t0,
                  "expect": f"{len(FUNCS)} / {len(TABLES)}",
                  "pass": f0 == len(FUNCS) and t0 == len(TABLES)})

    diff_fwd, _ = preflight(DB)
    steps.append({"step": "3_preflight_after_forward", "diff_lines": diff_fwd, "pass": diff_fwd == 0})

    # 2 倒序回滚
    r2 = run(DB, files=[rb["preference_profiles"], rb["context_snapshot"],
                        rb["behavior_events"], rb["approval_chain"]])
    steps.append({"step": "4_rollback_reverse_order", "rc": r2.returncode,
                  "pass": r2.returncode == 0, "log": (r2.stderr or "")[-1200:]})

    f1, t1 = count_objects()
    steps.append({"step": "5_objects_after_rollback", "functions": f1, "tables": t1,
                  "expect": "0 / 0", "pass": f1 == 0 and t1 == 0})

    # 既有基线表不能被顺手删掉
    base = int(scalar(DB, "select count(*) from pg_tables where schemaname='public' "
                          "and tablename in ('tasks','courses','timer_sessions','semesters')") or 0)
    steps.append({"step": "6_baseline_tables_intact", "found": base, "expect": 4, "pass": base == 4})

    # 3 再前滚：只重放 M1 的 4 个迁移。
    # 既有基线（2026090*–202610080001）本身不幂等（create type 会重报），
    # 那是基线设计如此，不属于 M1 的回滚责任；因此这里只验证「回滚后我的 4 个能干净重放」。
    m1_fwd = [f for f in fwd if f.name.startswith(("202611230003", "20261126000"))]
    r3 = run(DB, files=m1_fwd)
    f2, t2 = count_objects()
    diff_again, _ = preflight(DB)
    steps.append({"step": "7_forward_again", "rc": r3.returncode,
                  "functions": f2, "tables": t2, "preflight_diff_lines": diff_again,
                  "pass": r3.returncode == 0 and f2 == len(FUNCS) and t2 == len(TABLES) and diff_again == 0,
                  "log": (r3.stderr or "")[-800:]})

    if not a.keep:
        run("postgres", sql=f'drop database if exists "{DB}"', stop=False)

    passed = sum(1 for s in steps if s["pass"])
    EVIDENCE.mkdir(parents=True, exist_ok=True)
    out = EVIDENCE / f"rollback-roundtrip-{datetime.now(timezone.utc).strftime('%Y%m%d')}.json"
    out.write_text(json.dumps({
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "database": "local isolated PostgreSQL",
        "summary": f"{passed}/{len(steps)} PASS",
        "steps": steps,
    }, ensure_ascii=False, indent=2), encoding="utf-8")

    for s in steps:
        print(f"{'PASS' if s['pass'] else 'FAIL'}  {s['step']}")
        if not s["pass"]:
            print("      ", json.dumps(s, ensure_ascii=False)[:600])
    print(f"\n{passed}/{len(steps)} PASS  证据：{out}")


def preflight(db: str) -> tuple[int, str]:
    r = run(db, files=[HERE / "preflight_schema_drift.sql"], stop=False)
    text = (r.stdout or "") + (r.stderr or "")
    lines = [ln for ln in text.splitlines() if re.match(r"^[ABC]_[A-Z_]+", ln.strip())]
    return len(lines), text


if __name__ == "__main__":
    main()
