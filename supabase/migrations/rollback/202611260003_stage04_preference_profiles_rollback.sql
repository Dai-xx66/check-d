-- 回滚：202611260003_stage04_preference_profiles.sql
--
-- 顺序：在 0001 回滚之前或之后都可以（偏好表不依赖行为事件表）。
-- **正式库执行须 M0 明确授权。** 注意：这张表存的是用户偏好，回滚即丢数据。
-- 幂等：可重复执行。

begin;

do $rb$
declare r record;
begin
    for r in select p.oid::regprocedure as sig
               from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public'
                and p.proname in ('upsert_preference_profile', 'get_preference_profile')
    loop
        execute format('drop function if exists %s', r.sig);
        raise notice 'ROLLBACK dropped function %', r.sig;
    end loop;
end
$rb$;

drop table if exists public.preference_profiles;

commit;
