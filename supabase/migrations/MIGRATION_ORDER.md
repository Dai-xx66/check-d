# 迁移顺序与回滚说明（M1 交付范围内）

> 给接手的人：本文件只覆盖 M1 交付的 **4 个迁移**与它们的回滚。
> 其余迁移（`2026090*`–`202610080001`）是既有基线，M1 未改动。
> **正式库执行任何 DDL 都必须先有 M0 明确授权**；本仓库只提供脚本，不代执行。

## 一、执行顺序

按文件名字典序执行即可，依赖关系如下（`→` 表示前者须先执行）：

| 序 | 迁移文件 | 建了什么 | 依赖 |
|---|---|---|---|
| 1 | `202611230003_approval_chain_v1.sql` | 四表（提案 / 审批 / 计划版本 / 时间块）+ 6 个函数 + RLS | 需要 `auth.users`（Supabase 自带）、`gen_random_uuid()` |
| 2 | `202611260001_stage04_behavior_events.sql` | `behavior_events` 表 + 2 个函数 + RLS | 需要 `tasks` 表（既有基线） |
| 3 | `202611260002_stage04_context_snapshot.sql` | `checkd_context_snapshot()` | 需要 `courses` / `course_schedule_rules` / `semesters` / `tasks` / `one_time_reminders` / `long_term_tasks` / `task_schedules`；**可选**依赖 `agent_task_occurrence_snapshots`（本仓库外，缺表时降级 `MISSING`） |
| 4 | `202611260003_stage04_preference_profiles.sql` | `preference_profiles` 表 + 2 个函数 + RLS | 需要 `auth.users` |

要点：

- **1 与 2–4 之间没有依赖**，可以互换；1 之所以排前面，只是因为它的编号来自 M3 的原始文件名。
- **2 必须早于 3**：3 的快照函数不读 `behavior_events`，但两者同属 stage04，按序执行可读性最好。
  （严格说 3 不依赖 2，但不要反过来压号，容易在别人的流水线里出岔。）
- 4 与 2、3 互不依赖。
- 四个迁移全部**只新增对象，不 `alter` 任何既有表**，所以对既有功能无回归面。

## 二、回滚

回滚脚本在 `supabase/migrations/rollback/`，**必须倒序执行**：

```bash
psql "$DSN" -f supabase/migrations/rollback/202611260003_stage04_preference_profiles_rollback.sql
psql "$DSN" -f supabase/migrations/rollback/202611260002_stage04_context_snapshot_rollback.sql
psql "$DSN" -f supabase/migrations/rollback/202611260001_stage04_behavior_events_rollback.sql
psql "$DSN" -f supabase/migrations/rollback/202611230003_approval_chain_v1_rollback.sql
```

| 回滚脚本 | 删什么 | 会不会丢数据 |
|---|---|---|
| `0003_..._preference_profiles_rollback.sql` | 2 函数 + 偏好表 | **会**（用户偏好） |
| `0002_..._context_snapshot_rollback.sql` | 1 函数 | 不会（该迁移不建表） |
| `0001_..._behavior_events_rollback.sql` | 2 函数 + 事件表 | **会**（行为事件） |
| `0003_approval_chain_v1_rollback.sql` | 6 函数 + 4 表 | **会**（提案与审批记录） |

倒序的原因：0001 的事件表被 0002 的快照函数在语义上引用；先删函数再删表，避免依赖挡住。
回滚脚本全部幂等，重复执行不会报错。

## 三、复验命令

```bash
# 1) Python 契约/算法测试（不需要数据库）
cd tools/m1-context && python -m unittest discover -p "test_*.py"        # 103 项

# 2) 隔离库行为验证（需要本地 PostgreSQL，见 isolated/README.md）
PG_BIN=<pgsql/bin> python tools/m1-context/isolated/run_isolated_verify.py   # 35 项

# 3) 两条 schema 路径（空库 / 旧库升级 / fail-closed）
PG_BIN=<pgsql/bin> python tools/m1-context/isolated/run_schema_paths.py      # 3 项

# 4) 正反向往返（新增）：全量前滚 → 倒序回滚 → 断言对象已清 → 再前滚
PG_BIN=<pgsql/bin> python tools/m1-context/isolated/run_rollback_roundtrip.py

# 5) 只读漂移预检（可对任意库跑，包括正式库；不改任何东西）
psql "$DSN" -f tools/m1-context/isolated/preflight_schema_drift.sql
```

## 四、边界

- 以上全部只在**本地隔离 PostgreSQL** 上执行过。**正式库执行次数仍为 0。**
- 隔离库不是 Supabase：`auth.uid()` 由 session 变量模拟，无真 JWT、无 PostgREST、无 realtime。
- 回滚脚本会删数据，正式库用之前需要 M0 授权 + 备份。
