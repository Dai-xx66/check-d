"""从隔离库导出「跑全了应该长这样」的对象清单，生成只读的漂移预检 SQL。

为什么要生成而不是手写：手写清单会因为我记错而误报/漏报。这里的期望值全部来自
「在本地隔离库把 9 个既有 migration + 3 个 stage04 migration 从头执行完」之后的实际结构，
所以它等价于「迁移跑全了应该长这样」。

为什么必须到列级：2026-11-29 M3 复核指出，只比表/函数/枚举会漏掉真实的漂移——
checkd-verify 踩到的全是列级问题（缺列、手工补列、默认值不符），
对象级脚本在那种库上会输出「空」并给出假阴性。

用法：
  PG_BIN=<pgsql/bin> python gen_preflight.py            # 默认连 127.0.0.1:55432/checkd_isolated
  PG_BIN=<pgsql/bin> python gen_preflight.py --port 55432 --db checkd_isolated

产出：同目录 preflight_schema_drift.sql（覆盖）
"""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = HERE / "preflight_schema_drift.sql"

# M0 2026-11-29 指出的问题：原先用一个固定排除表把这批表从期望里整个删掉，
# 结果是「不检查也不报告」——那种表缺了、多了、列不对，脚本一律输出空，等于假阴性。
# 现改为：不进期望（因为建表迁移不在本仓库），但**只要在目标库出现就单独报一行 D_**，
# 让它可见、可追踪，而不是被静默丢弃。
KNOWN_EXTERNAL_TABLES = {
    "agent_task_occurrence_snapshots":
        "建表迁移在 M3 的 PR #20（未合并），不在本仓库 supabase/migrations；"
        "本仓库的 checkd_context_snapshot 通过 to_regclass 探测它的存在性，缺表时降级 MISSING",
}


def psql(bin_dir: Path, port: int, db: str, sql: str) -> str:
    exe = bin_dir / ("psql.exe" if os.name == "nt" else "psql")
    p = subprocess.run(
        [str(exe), "-h", "127.0.0.1", "-p", str(port), "-U", "postgres", "-d", db,
         "-tA", "-F", "|", "-c", sql],
        capture_output=True, text=True, encoding="utf-8", errors="replace",
        env={**os.environ, "PGCLIENTENCODING": "UTF8"}, timeout=180,
    )
    if p.returncode != 0:
        sys.exit(f"psql 失败：\n{p.stderr[:800]}")
    return p.stdout


def q_list(items) -> str:
    return ", ".join(f"('{i}')" for i in items)


def q_cols(rows) -> str:
    return ",\n    ".join(
        f"('{t}', '{c}', '{d}', '{n}', '{dflt}')" for t, c, d, n, dflt in rows
    )


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=55432)
    ap.add_argument("--db", default="checkd_isolated")
    ap.add_argument("--pg-bin", default=os.environ.get("PG_BIN", ""))
    a = ap.parse_args()

    bin_dir = Path(a.pg_bin).expanduser() if a.pg_bin else Path("")
    exe = "psql.exe" if os.name == "nt" else "psql"
    if not bin_dir or not (bin_dir / exe).exists():
        sys.exit("需要 --pg-bin 或 PG_BIN 指向 PostgreSQL 的 bin 目录")

    external = sorted(KNOWN_EXTERNAL_TABLES)
    ext_list = ", ".join(f"'{t}'" for t in external)
    ext_notes = ",\n    ".join(
        f"('{t}', '{note.replace(chr(39), chr(39)*2)}')" for t, note in KNOWN_EXTERNAL_TABLES.items())

    tables = [r for r in psql(bin_dir, a.port, a.db,
        f"select tablename from pg_tables where schemaname='public' "
        f"and tablename not in ({ext_list}) order by 1;").splitlines() if r]
    funcs = [r for r in psql(bin_dir, a.port, a.db,
        "select distinct p.proname from pg_proc p join pg_namespace n on n.oid=p.pronamespace "
        "where n.nspname='public' and p.proname not in "
        "('armor','dearmor','crypt','gen_salt','digest','hmac','encrypt','decrypt','encrypt_iv',"
        "'decrypt_iv','gen_random_bytes','pgp_armor_headers','pgp_key_id','pgp_pub_decrypt',"
        "'pgp_pub_decrypt_bytea','pgp_pub_encrypt','pgp_pub_encrypt_bytea','pgp_sym_decrypt',"
        "'pgp_sym_decrypt_bytea','pgp_sym_encrypt','pgp_sym_encrypt_bytea') order by 1;").splitlines() if r]
    enums = [r for r in psql(bin_dir, a.port, a.db,
        "select t.typname from pg_type t join pg_namespace n on n.oid=t.typnamespace "
        "where n.nspname='public' and t.typtype='e' order by 1;").splitlines() if r]

    col_rows = []
    for line in psql(bin_dir, a.port, a.db,
        f"select c.table_name, c.column_name, c.data_type, c.is_nullable, "
        f"coalesce(c.column_default,'') from information_schema.columns c "
        f"join pg_tables t on t.tablename=c.table_name and t.schemaname='public' "
        f"where c.table_schema='public' and c.table_name not in ({ext_list}) "
        f"order by c.table_name, c.ordinal_position;").splitlines():
        parts = line.split("|")
        if len(parts) == 5:
            col_rows.append(tuple(p.replace("'", "''") for p in parts))

    sql = f"""-- 正式库 schema 漂移预检（**只读**，不改任何东西）
--
-- 由 gen_preflight.py 自动生成，请勿手改。
-- 期望值来源：在本地隔离库把 9 个既有 migration + 3 个 stage04 migration 从头执行后，
-- 从 pg_tables / pg_proc / pg_type / information_schema.columns 导出的实际结构。
-- 因此它等价于「迁移跑全了应该长这样」，不是我手写的清单。
--
-- 检查两层（2026-11-29 按 M3 复核意见补了列级——只比对象会漏掉真实漂移，那种库上会假阴性）：
--   对象层：缺表 / 缺函数 / 缺枚举 / 多出的表
--   列层  ：缺列 / 类型不符 / 可空性差异 / 多出的列
--
-- 用法：psql "<连接串>" -f preflight_schema_drift.sql
-- 输出为空 = 两层都没有差异。

\\pset pager off

with expected_tables(name) as (values
    {q_list(tables)}
),
expected_functions(name) as (values
    {q_list(funcs)}
),
expected_enums(name) as (values
    {q_list(enums)}
),
expected_columns(tbl, col, dtype, nullable, dflt) as (values
    {q_cols(col_rows)}
),
known_external(tbl, why) as (values
    {ext_notes}
),
actual_tables as (
  select tablename as name from pg_tables where schemaname = 'public'
),
actual_functions as (
  select distinct p.proname as name from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public'
),
actual_enums as (
  select t.typname as name from pg_type t
  join pg_namespace n on n.oid = t.typnamespace
  where n.nspname = 'public' and t.typtype = 'e'
),
actual_columns as (
  select c.table_name as tbl, c.column_name as col, c.data_type as dtype,
         c.is_nullable as nullable, coalesce(c.column_default,'') as dflt
  from information_schema.columns c
  join pg_tables t on t.tablename = c.table_name and t.schemaname = 'public'
  where c.table_schema = 'public'
    and c.table_name not in ({ext_list})
)
select 'A_MISSING_TABLE' as severity, e.name as object, '' as detail,
       'migration 建了这张表，库里没有 —— 迁移没跑全' as note
from expected_tables e
where not exists (select 1 from actual_tables a where a.name = e.name)

union all
select 'A_MISSING_TABLE', a.name, '',
       '库里有这张表，仓库 migration 里没有 —— 手工创建或未合并分支'
from actual_tables a
where not exists (select 1 from expected_tables e where e.name = a.name)
  and not exists (select 1 from known_external k where k.tbl = a.name)   -- 已知外部表走 D_ 行，不再重复报 A_
  and a.name not like 'pg_%' and a.name <> 'spatial_ref_sys'

union all
select 'A_MISSING_FUNCTION', e.name, '',
       'migration 建了这个函数，库里没有 —— 迁移没跑全'
from expected_functions e
where not exists (select 1 from actual_functions a where a.name = e.name)

union all
select 'A_MISSING_ENUM', e.name, '',
       'migration 建了这个枚举，库里没有 —— 迁移没跑全'
from expected_enums e
where not exists (select 1 from actual_enums a where a.name = e.name)

union all
select 'B_MISSING_COLUMN', e.tbl || '.' || e.col, '期望 ' || e.dtype,
       '表在、但这一列没有 —— 典型的手工建表/漏迁移表现'
from expected_columns e
where exists (select 1 from actual_tables a where a.name = e.tbl)
  and not exists (select 1 from actual_columns a where a.tbl = e.tbl and a.col = e.col)

union all
select 'B_TYPE_MISMATCH', e.tbl || '.' || e.col, '期望 ' || e.dtype || '，实际 ' || a.dtype,
       '列类型不一致 —— 两套迁移对同一列定义不同'
from expected_columns e
join actual_columns a on a.tbl = e.tbl and a.col = e.col
where a.dtype <> e.dtype

union all
select 'C_NULLABLE_DIFF', e.tbl || '.' || e.col, '期望 ' || e.nullable || '，实际 ' || a.nullable,
       '可空性不一致（提示级，不一定是错）'
from expected_columns e
join actual_columns a on a.tbl = e.tbl and a.col = e.col
where a.nullable <> e.nullable

union all
select 'C_EXTRA_COLUMN', a.tbl || '.' || a.col, a.dtype,
       '库里有这一列、migration 里没有（提示级：可能是手工补的列）'
from actual_columns a
where exists (select 1 from expected_tables t where t.name = a.tbl)
  and not exists (select 1 from expected_columns e where e.tbl = a.tbl and e.col = a.col)

union all
select 'D_KNOWN_EXTERNAL_TABLE', e.tbl, '存在', e.why
from known_external e
where exists (select 1 from pg_tables t where t.schemaname = 'public' and t.tablename = e.tbl)

order by severity, object;
"""
    OUT.write_text(sql, encoding="utf-8")
    print(f"wrote {OUT}")
    print(f"  期望：{len(tables)} 表 / {len(funcs)} 函数 / {len(enums)} 枚举 / {len(col_rows)} 列")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
