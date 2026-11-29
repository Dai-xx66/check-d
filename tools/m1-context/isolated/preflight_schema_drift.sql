-- 正式库 schema 漂移预检（**只读**，不改任何东西）
--
-- 用途：在正式库或任何待检库上跑一遍，看「仓库 migration 期望的对象」与「库里实际对象」
-- 差在哪里。产出四类行：
--   MISSING_TABLE / MISSING_FUNCTION / MISSING_ENUM  → migration 建了但库里没有（迁移没跑全）
--   EXTRA_TABLE                                      → 库里有但仓库 migration 里没有（手工创建 / 未合并分支）
--
-- 期望清单来源：在本地隔离库上把 9 个既有 migration + 3 个 stage04 migration 从头执行后，
-- 从 pg_tables / pg_proc / pg_type 导出的实际对象（不是手写的），所以它等价于「跑全了应该长这样」。
-- pgcrypto 扩展自带的函数（armor/digest/encrypt/pgp_* 等）已排除，只列仓库自己建的。
--
-- 用法：
--   psql "<正式库连接串>" -f preflight_schema_drift.sql
-- 输出为空 = 没有漂移。

\pset pager off

with expected_tables(name) as (
  values
    ('ad_hoc_timer_intervals'), ('ad_hoc_timers'), ('alarm_rules'),
    ('behavior_events'), ('course_schedule_rules'), ('course_share_packages'),
    ('courses'), ('daily_item_overrides'), ('devices'), ('holidays'),
    ('long_term_tasks'), ('notifications'), ('one_time_reminders'),
    ('plan_tasks'), ('plans'), ('preference_profiles'), ('profiles'),
    ('reminder_rules'), ('reviews'), ('schedule_template_segments'),
    ('schedule_templates'), ('semesters'), ('tag_revisions'), ('tags'),
    ('task_completions'), ('task_revisions'), ('task_schedules'), ('tasks'),
    ('timer_sessions'), ('user_preferences')
),
expected_functions(name) as (
  values
    ('append_behavior_event'), ('checkd_context_snapshot'),
    ('create_course_share'), ('delete_course_share'), ('fetch_course_share'),
    ('get_preference_profile'), ('handle_new_user'),
    ('list_behavior_events'), ('set_updated_at'), ('upsert_preference_profile')
),
expected_enums(name) as (
  values
    ('check_mode'), ('holiday_type'), ('plan_type'), ('review_type'),
    ('schedule_type'), ('sync_operation'), ('task_status'), ('task_type')
),
actual_tables as (
  select tablename as name from pg_tables where schemaname = 'public'
),
actual_functions as (
  select distinct p.proname as name
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
),
actual_enums as (
  select t.typname as name
  from pg_type t join pg_namespace n on n.oid = t.typnamespace
  where n.nspname = 'public' and t.typtype = 'e'
)
select 'MISSING_TABLE' as kind, e.name as object,
       'migration 里建了，库里没有 —— 迁移没跑全' as note
from expected_tables e
where not exists (select 1 from actual_tables a where a.name = e.name)

union all
select 'MISSING_FUNCTION', e.name,
       'migration 里建了，库里没有 —— 迁移没跑全'
from expected_functions e
where not exists (select 1 from actual_functions a where a.name = e.name)

union all
select 'MISSING_ENUM', e.name,
       'migration 里建了，库里没有 —— 迁移没跑全'
from expected_enums e
where not exists (select 1 from actual_enums a where a.name = e.name)

union all
select 'EXTRA_TABLE', a.name,
       '库里有，但仓库 migration 里没有 —— 手工创建或未合并分支（如 occurrence 表）'
from actual_tables a
where not exists (select 1 from expected_tables e where e.name = a.name)
  and a.name not like 'pg_%'
  and a.name not in ('spatial_ref_sys')

order by kind, object;
