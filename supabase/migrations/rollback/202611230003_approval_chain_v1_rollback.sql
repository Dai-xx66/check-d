-- 回滚：202611230003_approval_chain_v1.sql
--
-- 删 6 个函数 + 4 张表。**正式库执行须 M0 明确授权**；这四张表存的是提案与审批记录，回滚即丢。
-- 表删除顺序：先子表后父表（approvals → proposals，time_blocks → plan_versions），否则外键挡。
-- 幂等：可重复执行。

begin;

-- 1) 6 个函数
do $rb$
declare r record;
begin
    for r in select p.oid::regprocedure as sig
               from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public'
                and p.proname in ('create_plan_proposal', 'request_plan_approval',
                                  'bind_plan_approval_token', 'get_plan_approval_preview',
                                  'apply_approved_plan', 'reject_plan_proposal')
    loop
        execute format('drop function if exists %s', r.sig);
        raise notice 'ROLLBACK dropped function %', r.sig;
    end loop;
end
$rb$;

-- 2) 四张表：子表先走
drop table if exists public.agent_plan_approvals;
drop table if exists public.agent_plan_proposals;
drop table if exists public.task_time_blocks;
drop table if exists public.task_plan_versions;

commit;
