-- 完成态语义验证（2026-11-29 M0 最终验收要求）
--
-- 口径：
--   · 单次任务 → one_time_reminders.completed_at
--   · 周期任务 → task_completions 里窗口内 is_success 的那条
--   · 仅计时（timer_sessions）不参与判定
--
-- 覆盖：未完成 → 完成 → 撤销；仅计时不等于完成；窗口外/失败记录不算；负荷计数回归。
-- 依赖 03_snapshot.sql 的数据（账号 a、周四窗口 2026-11-26）。

\set ON_ERROR_STOP 1
\pset pager off

-- 造一个单次任务（03 里只有长期任务）
insert into public.tasks (id, user_id, name, type, color, status)
values ('a0000000-0000-0000-0000-0000000000d1', '11111111-1111-1111-1111-111111111111',
        '单次-交报告', 'one_time', 1, 'active')
on conflict do nothing;

insert into public.one_time_reminders (task_id, user_id, scheduled_at, planned_date, due_date, completed_at)
values ('a0000000-0000-0000-0000-0000000000d1', '11111111-1111-1111-1111-111111111111',
        '2026-11-26T09:00:00Z', '2026-11-26', '2026-11-27', null)
on conflict (task_id) do update set completed_at = null;

-- 清掉上一轮可能残留的完成记录
delete from public.task_completions where user_id = '11111111-1111-1111-1111-111111111111';
delete from public.timer_sessions   where user_id = '11111111-1111-1111-1111-111111111111';

\echo ''
\echo '===== P1. 单次任务：未完成 ====='
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
select 'P1 => completed=' || (t->>'completed') || ' known=' || (s->'workload'->>'known_minutes')
       || ' unknown=' || (s->'workload'->>'unknown_estimate_count')
       || ' open=' || (s->'workload'->>'open_task_count')
from (select public.checkd_context_snapshot('2026-11-26','2026-11-26') as s) q,
     jsonb_array_elements(q.s -> 'tasks') t
where t->>'task_id' = 'a0000000-0000-0000-0000-0000000000d1';
rollback;

\echo ''
\echo '===== P2. 单次任务：勾选完成（写 completed_at）→ 应 completed=true，open 减 1 ====='
update public.one_time_reminders set completed_at = now()
where task_id = 'a0000000-0000-0000-0000-0000000000d1';
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
select 'P2 => completed=' || (t->>'completed') || ' open=' || (s->'workload'->>'open_task_count')
       || ' unknown=' || (s->'workload'->>'unknown_estimate_count')
from (select public.checkd_context_snapshot('2026-11-26','2026-11-26') as s) q,
     jsonb_array_elements(q.s -> 'tasks') t
where t->>'task_id' = 'a0000000-0000-0000-0000-0000000000d1';
rollback;

\echo ''
\echo '===== P3. 单次任务：撤销完成 → 应回到 false ====='
update public.one_time_reminders set completed_at = null
where task_id = 'a0000000-0000-0000-0000-0000000000d1';
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
select 'P3 => completed=' || (t->>'completed') || ' known=' || (s->'workload'->>'known_minutes')
       || ' open=' || (s->'workload'->>'open_task_count')
from (select public.checkd_context_snapshot('2026-11-26','2026-11-26') as s) q,
     jsonb_array_elements(q.s -> 'tasks') t
where t->>'task_id' = 'a0000000-0000-0000-0000-0000000000d1';
rollback;

\echo ''
\echo '===== P4. 仅计时不等于完成（给单次任务塞一条跑完的计时）====='
insert into public.timer_sessions (task_id, user_id, started_at, ended_at, duration_seconds, state)
values ('a0000000-0000-0000-0000-0000000000d1', '11111111-1111-1111-1111-111111111111',
        '2026-11-26T09:05:00Z', '2026-11-26T09:30:00Z', 1500, 'finished');
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
select 'P4 => completed=' || (t->>'completed') || '（有 1500 秒计时记录，仍应为 false）'
from (select public.checkd_context_snapshot('2026-11-26','2026-11-26') as s) q,
     jsonb_array_elements(q.s -> 'tasks') t
where t->>'task_id' = 'a0000000-0000-0000-0000-0000000000d1';
rollback;
delete from public.timer_sessions where user_id = '11111111-1111-1111-1111-111111111111';

\echo ''
\echo '===== P5. 周期任务：窗口内成功完成记录 → completed=true，known 归零 ====='
insert into public.task_completions (task_id, user_id, local_date, timezone, is_success)
values ('a0000000-0000-0000-0000-0000000000c1', '11111111-1111-1111-1111-111111111111',
        '2026-11-26', 'Asia/Shanghai', true);
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
select 'P5 => completed=' || (t->>'completed') || ' known=' || (s->'workload'->>'known_minutes')
from (select public.checkd_context_snapshot('2026-11-26','2026-11-26') as s) q,
     jsonb_array_elements(q.s -> 'tasks') t
where t->>'task_id' = 'a0000000-0000-0000-0000-0000000000c1';
rollback;

\echo ''
\echo '===== P6. 周期任务：窗口外的完成记录不算 ====='
update public.task_completions set local_date = '2026-11-20'
where task_id = 'a0000000-0000-0000-0000-0000000000c1';
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
select 'P6 => completed=' || (t->>'completed') || ' known=' || (s->'workload'->>'known_minutes')
from (select public.checkd_context_snapshot('2026-11-26','2026-11-26') as s) q,
     jsonb_array_elements(q.s -> 'tasks') t
where t->>'task_id' = 'a0000000-0000-0000-0000-0000000000c1';
rollback;

\echo ''
\echo '===== P7. 周期任务：is_success=false 不算完成 ====='
update public.task_completions set local_date = '2026-11-26', is_success = false
where task_id = 'a0000000-0000-0000-0000-0000000000c1';
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
select 'P7 => completed=' || (t->>'completed') || ' known=' || (s->'workload'->>'known_minutes')
from (select public.checkd_context_snapshot('2026-11-26','2026-11-26') as s) q,
     jsonb_array_elements(q.s -> 'tasks') t
where t->>'task_id' = 'a0000000-0000-0000-0000-0000000000c1';
rollback;

\echo ''
\echo '===== P8. 负荷回归：干净状态下三个计数回到基线 ====='
delete from public.task_completions where user_id = '11111111-1111-1111-1111-111111111111';
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
select 'P8 => known=' || (s->'workload'->>'known_minutes')
       || ' unknown=' || (s->'workload'->>'unknown_estimate_count')
       || ' open=' || (s->'workload'->>'open_task_count')
from (select public.checkd_context_snapshot('2026-11-26','2026-11-26') as s) q;
rollback;