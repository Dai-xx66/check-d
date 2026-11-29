-- 回滚：202611260001_stage04_behavior_events.sql
--
-- 用途：隔离环境与灾备回退。**正式库执行须 M0 明确授权**，本文件不由 M1 自行在生产执行。
-- 顺序：必须在 0002 / 0003 回滚之前执行（快照函数会读这张表）。
-- 幂等：可重复执行；对象不存在时跳过。

begin;

-- 1) 函数（先函数后表，避免依赖挡住）
do $rb$
declare r record;
begin
    for r in select p.oid::regprocedure as sig
               from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public'
                and p.proname in ('append_behavior_event', 'list_behavior_events')
    loop
        execute format('drop function if exists %s', r.sig);
        raise notice 'ROLLBACK dropped function %', r.sig;
    end loop;
end
$rb$;

-- 2) 表（策略随表一起消失）
drop table if exists public.behavior_events;

commit;
