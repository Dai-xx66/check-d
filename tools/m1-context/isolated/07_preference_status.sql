-- 偏好 status 三态 + 历史超范围时段的分组验证（本地隔离库）
\set ON_ERROR_STOP on

-- 准备一个测试账号
insert into auth.users (id, email)
values ('22222222-2222-2222-2222-222222222222', 'pref-status@test.local')
on conflict (id) do nothing;

-- 清掉上一轮残留（可重跑）
delete from public.preference_profiles
 where user_id = '22222222-2222-2222-2222-222222222222';

begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}';

\echo ''
\echo '===== S1. 无行时读 → preference_status=unset / status=absent ====='
select 'S1 => status=' || (p->>'status') || ' pref=' || (p->>'preference_status')
from (select public.get_preference_profile() as p) t;

\echo ''
\echo '===== S2. 正常保存（不传 status）→ active ====='
select 'S2 写入 => status=' || (r->>'status') || ' pref=' || (r->>'preference_status') || ' v=' || (r->>'data_version')
from (select public.upsert_preference_profile(
        '{"confirm":true,"preferred_slots":[{"weekday":4,"start_minute":710,"end_minute":800}],
          "focus_minutes":25,"break_minutes":5}'::jsonb, 0) as r) t;

select 'S2 读回 => pref=' || (p->>'preference_status') || ' 可用段=' || jsonb_array_length(p->'usable_slots')
                  || ' 失效段=' || jsonb_array_length(p->'invalid_slots')
from (select public.get_preference_profile() as p) t;

\echo ''
\echo '===== S3. 主动清空 → cleared，且内容必须真被清空 ====='
select 'S3 写入 => status=' || (r->>'status') || ' pref=' || (r->>'preference_status')
from (select public.upsert_preference_profile('{"confirm":true,"status":"cleared"}'::jsonb, 1) as r) t;

select 'S3 读回 => pref=' || (p->>'preference_status') || ' 段数=' || jsonb_array_length(p->'preferred_slots')
                  || ' focus=' || coalesce(p->>'focus_minutes','(空)')
from (select public.get_preference_profile() as p) t;

\echo ''
\echo '===== S4. 写入 unset 必须被拒（unset = 没有这一行，不是可写的值）====='
do $t$
begin
  begin
    perform public.upsert_preference_profile('{"confirm":true,"status":"unset"}'::jsonb, 2);
    raise exception 'FAIL: 写入 unset 竟然成功了';
  exception when others then
    if sqlerrm like '%INVALID_STATUS%' then
      raise notice 'S4 => 正确拒绝 INVALID_STATUS';
    else
      raise exception 'FAIL: 错误码不对（%）', sqlerrm;
    end if;
  end;
end
$t$;

commit;

-- ===== S5. 历史超范围时段：原样保留、标记失效、不参与可用集 =====
-- 这里用 postgres 身份直接写，模拟「迁移前就存在的脏数据」——正是线上会遇到的那种。
update public.preference_profiles
   set preferred_slots = '[{"weekday":4,"start_minute":710,"end_minute":800},
                           {"weekday":9,"start_minute":100,"end_minute":200},
                           {"weekday":2,"start_minute":900,"end_minute":900}]'::jsonb,
       status = 'active'
 where user_id = '22222222-2222-2222-2222-222222222222';

begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}';
select 'S5 => 原始=' || jsonb_array_length(p->'preferred_slots')
           || ' 可用=' || jsonb_array_length(p->'usable_slots')
           || ' 失效=' || jsonb_array_length(p->'invalid_slots')
from (select public.get_preference_profile() as p) t;
commit;

\echo ''
\echo '===== 清理 ====='
delete from public.preference_profiles where user_id = '22222222-2222-2222-2222-222222222222';
