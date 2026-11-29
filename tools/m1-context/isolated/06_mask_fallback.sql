-- weekdays_mask 为 NULL 时的回退语义（2026-11-29 M2 复核指出）
--
-- 问题：Python 实现在 mask 为 null 时会回退到 weekdays 数组，SQL 里只用了 mask。
-- 于是同一条老数据（mask 列是后来加的、值为 null）在两边得到相反结论。
-- 修复：SQL 加 case 分支，mask 非空用位判断，为空用数组包含判断；两者都空则不做。
--
-- 本文件在真库上验这条修复，并给出与 Python 一致的预期。

\set ON_ERROR_STOP 1
\pset pager off

-- 造两个长期任务：
--   c4：mask=NULL、weekdays=[4]（周四）——应只在周四出现
--   c5：mask=NULL、weekdays=[]      ——应永不出现（fail closed）
insert into public.tasks (id, user_id, name, type, color, status)
values
  ('a0000000-0000-0000-0000-0000000000e4', '11111111-1111-1111-1111-111111111111', '只在周四-数组排期', 'long_term', 1, 'active'),
  ('a0000000-0000-0000-0000-0000000000e5', '11111111-1111-1111-1111-111111111111', '空排期任务', 'long_term', 1, 'active')
on conflict do nothing;

insert into public.long_term_tasks (task_id, user_id, check_mode, target_duration_seconds)
values
  ('a0000000-0000-0000-0000-0000000000e4', '11111111-1111-1111-1111-111111111111', 'timed', 600),
  ('a0000000-0000-0000-0000-0000000000e5', '11111111-1111-1111-1111-111111111111', 'timed', 600)
on conflict do nothing;

delete from public.task_schedules where task_id in
  ('a0000000-0000-0000-0000-0000000000e4','a0000000-0000-0000-0000-0000000000e5');

insert into public.task_schedules (task_id, user_id, schedule_type, weekdays, weekdays_mask, starts_on)
values
  ('a0000000-0000-0000-0000-0000000000e4', '11111111-1111-1111-1111-111111111111',
   'custom', '{4}'::smallint[], null, '2026-08-31'),
  ('a0000000-0000-0000-0000-0000000000e5', '11111111-1111-1111-1111-111111111111',
   'custom', '{}'::smallint[],  null, '2026-08-31');

\echo ''
\echo '===== Q1. mask=NULL + weekdays=[4]，周四（11-26）应出现 ====='
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
select 'Q1 周四 => ' || coalesce(string_agg(t->>'name', ' | '), '(无)')
from jsonb_array_elements(
  (select public.checkd_context_snapshot('2026-11-26','2026-11-26')::jsonb -> 'tasks')) t
where t->>'name' like '%数组排期%' or t->>'name' = '空排期任务';
rollback;

\echo ''
\echo '===== Q2. 同一任务，周三（11-25）不应出现 ====='
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
select 'Q2 周三 => ' || coalesce(string_agg(t->>'name', ' | '), '(无)')
from jsonb_array_elements(
  (select public.checkd_context_snapshot('2026-11-25','2026-11-25')::jsonb -> 'tasks')) t
where t->>'name' like '%数组排期%' or t->>'name' = '空排期任务';
rollback;

\echo ''
\echo '===== Q3. mask=非空时仍走位判断（4 = bit3 = 周四），周四出现、周五不出现 ====='
update public.task_schedules set weekdays_mask = 8, weekdays = '{1,2,3,4,5,6,7}'::smallint[]
where task_id = 'a0000000-0000-0000-0000-0000000000e4';
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
select 'Q3 周四(mask=8) => ' || coalesce(string_agg(t->>'name', ' | '), '(无)')
from jsonb_array_elements(
  (select public.checkd_context_snapshot('2026-11-26','2026-11-26')::jsonb -> 'tasks')) t
where t->>'name' like '%数组排期%';
select 'Q3 周五(mask=8) => ' || coalesce(string_agg(t->>'name', ' | '), '(无)')
from jsonb_array_elements(
  (select public.checkd_context_snapshot('2026-11-27','2026-11-27')::jsonb -> 'tasks')) t
where t->>'name' like '%数组排期%';
rollback;

-- 收尾：清掉本文件造的数据，避免影响其他脚本的可重跑
delete from public.task_schedules where task_id in
  ('a0000000-0000-0000-0000-0000000000e4','a0000000-0000-0000-0000-0000000000e5');
delete from public.long_term_tasks where task_id in
  ('a0000000-0000-0000-0000-0000000000e4','a0000000-0000-0000-0000-0000000000e5');
delete from public.tasks where id in
  ('a0000000-0000-0000-0000-0000000000e4','a0000000-0000-0000-0000-0000000000e5');