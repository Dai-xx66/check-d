-- 回滚：202611260002_stage04_context_snapshot.sql
--
-- 只删函数，不碰任何表（这个迁移本身没有建表）。
-- **正式库执行须 M0 明确授权。**
-- 幂等：可重复执行。

begin;

do $rb$
declare r record;
begin
    for r in select p.oid::regprocedure as sig
               from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public'
                and p.proname = 'checkd_context_snapshot'
    loop
        execute format('drop function if exists %s', r.sig);
        raise notice 'ROLLBACK dropped function %', r.sig;
    end loop;
end
$rb$;

commit;
