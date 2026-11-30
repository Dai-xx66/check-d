-- =====================================================================
-- CheckD 审批链迁移 v1（M3 选型 A：token_digest 契约，服务端现状）
-- 单一 schema 目标 + 旧 schema 收敛 + 目标一致性校验（fail-closed）
--
-- 【来源与责任划分】
--   表结构、RLS、6 个函数：原样取自 M3 的 202611230003_approval_chain_v1.sql
--     （她在 PR #24 的 docs/integration/m3-sql-review/forward/ 下提供，本文件是它的唯一入库副本）。
--   段 2「收敛」与段 5「校验」由 M1 追加，用于回应 M0 2026-11-29 收口指令第二节：
--     旧库里这四张表已存在但缺列/默认值不符，而 create table if not exists 不会修既有表,
--     于是「跑完 migration」和「schema 达标」是两件事。本文件把两者合并。
--
-- 【幂等】可重复执行：建表 if not exists、加列 if not exists、索引 if not exists、
--   函数 create or replace、策略 drop if exists 后重建。
-- 【fail-closed】段 5 逐列比对类型/可空/默认值，任何一项不达标直接 raise，
--   不让「脚本跑过了」被当成「schema 对了」。类型冲突不自动改（可能有损），直接报 BLOCKED。
-- 【回滚】supabase/migrations/rollback/202611230003_approval_chain_v1_rollback.sql
--   （2026-11-30 修正：此前指向 docs/integration/ 下的副本；那份是 PR #24 的文档副本，
--     合并后不应再作为回滚来源。仓库内唯一回滚入口是上面这一份。）
-- =====================================================================

-- ---------- 目标列规格（本文件唯一的「应该长什么样」定义） ----------
-- 段 2 与段 5 都读这张表，避免两处各写一份而漂移。
create temp table if not exists m1_schema_target (
    tbl          text,
    col          text,
    ddl_type     text,
    not_null     boolean,
    col_default  text
);  -- 不能写 on commit drop：psql 逐条自动提交，会在建完立刻被丢掉

insert into m1_schema_target (tbl, col, ddl_type, not_null, col_default) values
  ('agent_plan_proposals','id','uuid',true,'gen_random_uuid()'),
  ('agent_plan_proposals','user_id','uuid',true,null),
  ('agent_plan_proposals','source_snapshot_version','text',true,null),
  ('agent_plan_proposals','source_data_version','bigint',false,null),
  ('agent_plan_proposals','course_occurrence_digest','text',true,null),
  ('agent_plan_proposals','changes','jsonb',true,null),
  ('agent_plan_proposals','change_digest','text',true,null),
  ('agent_plan_proposals','rules_version','text',true,null),
  ('agent_plan_proposals','starts_on','date',true,null),
  ('agent_plan_proposals','ends_on','date',true,null),
  ('agent_plan_proposals','status','text',true,'''proposed'''),
  ('agent_plan_proposals','expires_at','timestamptz',true,null),
  ('agent_plan_proposals','created_at','timestamptz',true,'now()'),
  ('agent_plan_proposals','decided_at','timestamptz',false,null),
  ('agent_plan_proposals','applied_at','timestamptz',false,null),
  ('agent_plan_proposals','buffer_minutes','integer',false,null),
  ('agent_plan_proposals','risk_summary','jsonb',false,null),
  ('agent_plan_proposals','apply_result','jsonb',false,null),
  ('agent_plan_proposals','idempotency_key','text',true,null),
  ('agent_plan_approvals','id','uuid',true,'gen_random_uuid()'),
  ('agent_plan_approvals','proposal_id','uuid',true,null),
  ('agent_plan_approvals','user_id','uuid',true,null),
  ('agent_plan_approvals','status','text',true,'''pending'''),
  ('agent_plan_approvals','token_digest','text',false,null),
  ('agent_plan_approvals','request_idempotency_key','text',false,null),
  ('agent_plan_approvals','expires_at','timestamptz',true,null),
  ('agent_plan_approvals','created_at','timestamptz',true,'now()'),
  ('agent_plan_approvals','decided_at','timestamptz',false,null),
  ('task_plan_versions','id','uuid',true,'gen_random_uuid()'),
  ('task_plan_versions','user_id','uuid',true,null),
  ('task_plan_versions','revision','integer',true,null),
  ('task_plan_versions','source_snapshot_version','text',true,null),
  ('task_plan_versions','starts_on','date',true,null),
  ('task_plan_versions','ends_on','date',true,null),
  ('task_plan_versions','status','text',true,'''applied'''),
  ('task_plan_versions','created_at','timestamptz',true,'now()'),
  ('task_plan_versions','applied_at','timestamptz',false,null),
  ('task_plan_versions','sync_version','bigint',true,'1'),
  ('task_time_blocks','id','uuid',true,'gen_random_uuid()'),
  ('task_time_blocks','user_id','uuid',true,null),
  ('task_time_blocks','plan_version_id','uuid',true,null),
  ('task_time_blocks','task_id','uuid',true,null),
  ('task_time_blocks','starts_at','timestamptz',true,null),
  ('task_time_blocks','ends_at','timestamptz',true,null),
  ('task_time_blocks','planned_seconds','integer',true,null),
  ('task_time_blocks','sync_version','bigint',true,'1'),
  ('task_time_blocks','deleted_at','timestamptz',false,null),
  ('task_time_blocks','created_at','timestamptz',true,'now()');

-- ---------- 段 1：建表（全新库路径） ----------
-- ---------- 表 1：agent_plan_proposals ----------
create table if not exists public.agent_plan_proposals (
    id                       uuid primary key default gen_random_uuid(),
    user_id                  uuid not null references auth.users(id) on delete cascade,
    source_snapshot_version  text not null,
    source_data_version      bigint,
    course_occurrence_digest text not null,
    changes                  jsonb not null,
    change_digest            text not null,
    rules_version            text not null,
    starts_on                date not null,
    ends_on                  date not null,
    status                   text not null default 'proposed'
        check (status in ('proposed','approved','rejected','applied','expired')),
    expires_at               timestamptz not null,
    created_at               timestamptz not null default now(),
    decided_at               timestamptz,
    applied_at               timestamptz,
    buffer_minutes           integer,
    risk_summary             jsonb,
    apply_result             jsonb,
    idempotency_key          text not null
);

-- ---------- 表 2：agent_plan_approvals ----------
create table if not exists public.agent_plan_approvals (
    id                      uuid primary key default gen_random_uuid(),
    proposal_id             uuid not null references public.agent_plan_proposals(id) on delete cascade,
    user_id                 uuid not null references auth.users(id) on delete cascade,
    status                  text not null default 'pending'
        check (status in ('pending','approved','rejected','expired')),
    token_digest            text check (token_digest is null or token_digest ~ '^[0-9a-f]{64}$'),
    request_idempotency_key text,
    expires_at              timestamptz not null,
    created_at              timestamptz not null default now(),
    decided_at              timestamptz
);

-- ---------- 表 3：task_plan_versions（apply 落点，服务端快照回读） ----------
create table if not exists public.task_plan_versions (
    id                      uuid primary key default gen_random_uuid(),
    user_id                 uuid not null references auth.users(id) on delete cascade,
    revision                integer not null,
    source_snapshot_version text not null,
    starts_on               date not null,
    ends_on                 date not null,
    status                  text not null default 'applied'
        check (status in ('applied','superseded')),
    created_at              timestamptz not null default now(),
    applied_at              timestamptz,
    sync_version            bigint not null default 1
);

-- ---------- 表 4：task_time_blocks（apply 落点，服务端快照回读） ----------
create table if not exists public.task_time_blocks (
    id               uuid primary key default gen_random_uuid(),
    user_id          uuid not null references auth.users(id) on delete cascade,
    plan_version_id  uuid not null references public.task_plan_versions(id) on delete cascade,
    task_id          uuid not null,
    starts_at        timestamptz not null,
    ends_at          timestamptz not null,
    planned_seconds  integer not null,
    sync_version     bigint not null default 1,
    deleted_at       timestamptz,
    created_at       timestamptz not null default now(),
    check (ends_at > starts_at),
    check (planned_seconds > 0)
);

-- ---------- 段 2：收敛旧 schema → 目标（旧库升级路径） ----------
-- 为什么必须单独一段：create table if not exists 对已存在的表是空操作，
-- 旧库里缺的列不会因为「又跑了一次 migration」而出现。
do $repair$
declare
    r record;
    v_type text;
    v_nullable text;
    v_nulls bigint;
begin
    for r in select * from m1_schema_target loop
        -- 2.1 缺列就补（先按目标类型加成可空，避免旧行无法插入）
        if not exists (
            select 1 from information_schema.columns
             where table_schema = 'public' and table_name = r.tbl and column_name = r.col
        ) then
            execute format('alter table public.%I add column %I %s', r.tbl, r.col, r.ddl_type);
            raise notice 'REPAIR added %.% %', r.tbl, r.col, r.ddl_type;
        end if;

        -- 2.2 类型冲突不自动改：可能有损，交人工判定（fail-closed）
        select data_type into v_type
          from information_schema.columns
         where table_schema = 'public' and table_name = r.tbl and column_name = r.col;
        if v_type is distinct from (
            case r.ddl_type
                when 'timestamptz' then 'timestamp with time zone'
                when 'timestamp'   then 'timestamp without time zone'
                when 'boolean'     then 'boolean'
                else r.ddl_type
            end) then
            -- 只有 varchar/bpchar 族允许等价放行
            if not (v_type like 'character%' and r.ddl_type like 'varchar%') then
                raise exception using
                    errcode = 'P0001',
                    message = format('SCHEMA_REPAIR_BLOCKED: %s.%s 类型为 %，目标为 %',
                                     r.tbl, r.col, v_type, r.ddl_type),
                    hint = '类型变更可能有损，需人工决定 USING 表达式后单独执行；本迁移不自动改。';
            end if;
        end if;

        -- 2.3 默认值一律对齐目标（有则 set，无则 drop），保证确定收敛
        if r.col_default is null then
            execute format('alter table public.%I alter column %I drop default', r.tbl, r.col);
        else
            execute format('alter table public.%I alter column %I set default %s',
                           r.tbl, r.col, r.col_default);
        end if;

        -- 2.4 可空性与目标对齐
        if r.not_null then
            execute format('select count(*) from public.%I where %I is null', r.tbl, r.col)
               into v_nulls;
            if v_nulls > 0 then
                if r.col_default is null then
                    raise exception using
                        errcode = 'P0001',
                        message = format('SCHEMA_REPAIR_BLOCKED: %s.%s 有 %s 行 NULL 且目标列无默认值',
                                         r.tbl, r.col, v_nulls),
                        hint = '先给出可接受的填充值并确认语义，再单独执行；本迁移不猜。';
                else
                    execute format('update public.%I set %I = %s where %I is null',
                                   r.tbl, r.col, r.col_default, r.col);
                    raise notice 'REPAIR backfilled %.% % 行', r.tbl, r.col, v_nulls;
                end if;
            end if;
            execute format('alter table public.%I alter column %I set not null', r.tbl, r.col);
        else
            execute format('alter table public.%I alter column %I drop not null', r.tbl, r.col);
        end if;
    end loop;
end
$repair$;

-- ---------- 段 3：索引（必须在列收敛之后建，否则旧库缺列会报错） ----------
create unique index if not exists agent_plan_proposals_uidx_ik
    on public.agent_plan_proposals (user_id, idempotency_key);
create index if not exists agent_plan_proposals_idx_owner
    on public.agent_plan_proposals (user_id, created_at desc);
create unique index if not exists agent_plan_approvals_uidx_req
    on public.agent_plan_approvals (proposal_id, request_idempotency_key)
    where request_idempotency_key is not null;
create index if not exists agent_plan_approvals_idx_token
    on public.agent_plan_approvals (token_digest);
create index if not exists task_plan_versions_idx_owner_rev
    on public.task_plan_versions (user_id, revision desc);
create index if not exists task_time_blocks_idx_owner
    on public.task_time_blocks (user_id, starts_at);
create index if not exists task_time_blocks_idx_plan
    on public.task_time_blocks (plan_version_id);

-- ---------- RLS：仅所有者可读，任何角色不可直写 ----------
alter table public.agent_plan_proposals  enable row level security;
alter table public.agent_plan_approvals  enable row level security;
alter table public.task_plan_versions    enable row level security;
alter table public.task_time_blocks      enable row level security;

drop policy if exists agent_plan_proposals_own_select on public.agent_plan_proposals;
create policy agent_plan_proposals_own_select on public.agent_plan_proposals
    for select to authenticated using (user_id = auth.uid());

drop policy if exists agent_plan_approvals_own_select on public.agent_plan_approvals;
create policy agent_plan_approvals_own_select on public.agent_plan_approvals
    for select to authenticated using (user_id = auth.uid());

drop policy if exists task_plan_versions_own_select on public.task_plan_versions;
create policy task_plan_versions_own_select on public.task_plan_versions
    for select to authenticated using (user_id = auth.uid());

drop policy if exists task_time_blocks_own_select on public.task_time_blocks;
create policy task_time_blocks_own_select on public.task_time_blocks
    for select to authenticated using (user_id = auth.uid());

-- 不为四张表创建 insert/update/delete 策略：用户与 anon 均不可直写，
-- 唯一写入路径是下列 security definer 函数。
revoke all on public.agent_plan_proposals from anon;
revoke all on public.agent_plan_approvals from anon;
revoke all on public.task_plan_versions from anon;
revoke all on public.task_time_blocks from anon;
revoke insert, update, delete, truncate on public.agent_plan_proposals from authenticated;
revoke insert, update, delete, truncate on public.agent_plan_approvals from authenticated;
revoke insert, update, delete, truncate on public.task_plan_versions from authenticated;
revoke insert, update, delete, truncate on public.task_time_blocks from authenticated;

-- =====================================================================

-- ---------- 段 5：目标一致性校验（不达标就阻断，不返回「成功」） ----------
do $verify$
declare
    r record;
    v_type text;
    v_nullable text;
    v_has_default boolean;
    v_bad text[] := '{}';
begin
    for r in select * from m1_schema_target loop
        select data_type, is_nullable, (column_default is not null)
          into v_type, v_nullable, v_has_default
          from information_schema.columns
         where table_schema = 'public' and table_name = r.tbl and column_name = r.col;

        if v_type is null then
            v_bad := v_bad || format('%s.%s 缺失', r.tbl, r.col);
            continue;
        end if;
        if v_type is distinct from (
            case r.ddl_type
                when 'timestamptz' then 'timestamp with time zone'
                when 'timestamp'   then 'timestamp without time zone'
                else r.ddl_type
            end) and not (v_type like 'character%' and r.ddl_type like 'varchar%') then
            v_bad := v_bad || format('%s.%s 类型 %s≠%s', r.tbl, r.col, v_type, r.ddl_type);
        end if;
        if (v_nullable = 'NO') is distinct from r.not_null then
            v_bad := v_bad || format('%s.%s 可空性不符', r.tbl, r.col);
        end if;
        if v_has_default is distinct from (r.col_default is not null) then
            v_bad := v_bad || format('%s.%s 默认值有无不符', r.tbl, r.col);
        end if;
    end loop;

    if array_length(v_bad, 1) > 0 then
        raise exception using
            errcode = 'P0001',
            message = format('SCHEMA_TARGET_MISMATCH: %s 项未达标', array_length(v_bad, 1)),
            detail = array_to_string(v_bad, '; ');
    end if;
    raise notice 'SCHEMA_TARGET_OK: 四张表 % 列全部达标', (select count(*) from m1_schema_target);
end
$verify$;

-- =====================================================================
-- 函数 1：create_plan_proposal（用户 JWT；幂等）
-- =====================================================================
create or replace function public.create_plan_proposal(
    p_from date,
    p_through date,
    p_expected_snapshot_version text,
    p_expected_course_digest text,
    p_rules_version text,
    p_idempotency_key text,
    p_changes jsonb,
    p_risk_summary jsonb,
    p_buffer_minutes integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user uuid := auth.uid();
    v_proposal public.agent_plan_proposals%rowtype;
    v_blockers text[] := '{}';
    v_item jsonb;
    v_task_ids uuid[];
    v_existing public.agent_plan_proposals%rowtype;
    v_digest text;
    v_bad_task_count integer;
begin
    if v_user is null then
        return jsonb_build_object('ok', false, 'code', 'AUTH_REQUIRED');
    end if;

    -- 幂等重放：同 (user, idempotency_key) 直接返回既有提案
    select * into v_existing
      from public.agent_plan_proposals
     where user_id = v_user and idempotency_key = p_idempotency_key
     limit 1;
    if found then
        return jsonb_build_object('ok', true, 'replayed', true,
            'proposal', to_jsonb(v_existing));
    end if;

    -- 参数校验
    if p_from is null or p_through is null or p_through < p_from
       or (p_through - p_from) > 30 then
        v_blockers := array_append(v_blockers, 'invalid_date_range');
    end if;
    if coalesce(p_expected_snapshot_version, '') = ''
       or coalesce(p_expected_course_digest, '') = ''
       or coalesce(p_rules_version, '') = '' then
        v_blockers := array_append(v_blockers, 'missing_snapshot_contract');
    end if;
    if coalesce(p_idempotency_key, '') = '' then
        v_blockers := array_append(v_blockers, 'missing_idempotency_key');
    end if;
    if p_buffer_minutes is not null and p_buffer_minutes < 0 then
        v_blockers := array_append(v_blockers, 'invalid_buffer_minutes');
    end if;
    if jsonb_typeof(p_changes) <> 'array' or coalesce(jsonb_array_length(p_changes), 0) = 0 then
        v_blockers := array_append(v_blockers, 'invalid_changes');
    else
        for v_item in select jsonb_array_elements(p_changes)
        loop
            if not (v_item ? 'task_id' and v_item ? 'starts_at'
                    and v_item ? 'ends_at' and v_item ? 'planned_seconds') then
                v_blockers := array_append(v_blockers, 'invalid_change_item');
                exit;
            end if;
        end loop;
    end if;

    if 'invalid_changes' = any(v_blockers) or 'invalid_change_item' = any(v_blockers) then
        return jsonb_build_object('ok', false, 'code', 'INVALID_CHANGES',
            'blockers', to_jsonb(v_blockers));
    end if;

    -- 任务归属校验：所有 task_id 必须是本人未删除的 active 任务
    select count(*) into v_bad_task_count
      from (select jsonb_array_elements(p_changes)->>'task_id' as tid) c
     where not exists (
        select 1 from public.tasks t
         where t.id::text = c.tid
           and t.user_id = v_user
           and t.deleted_at is null
           and t.status = 'active');

    if v_bad_task_count > 0 then
        v_blockers := array_append(v_blockers, 'task_not_owned_or_inactive');
    end if;

    -- 时间窗口校验：所有块必须落在 [p_from, p_through] 内
    if (select count(*) from (select jsonb_array_elements(p_changes) as blk) x
        where (x.blk->>'starts_at')::timestamptz::date < p_from
           or (x.blk->>'ends_at')::timestamptz::date > p_through) > 0 then
        v_blockers := array_append(v_blockers, 'change_outside_window');
    end if;

    if array_length(v_blockers, 1) > 0 then
        return jsonb_build_object('ok', false, 'code', 'PROPOSAL_REJECTED',
            'blockers', to_jsonb(v_blockers));
    end if;

    v_digest := encode(sha256(convert_to(p_changes::text, 'utf8')), 'hex');

    insert into public.agent_plan_proposals (
        user_id, source_snapshot_version, source_data_version,
        course_occurrence_digest, changes, change_digest, rules_version,
        starts_on, ends_on, status, expires_at, buffer_minutes, risk_summary,
        idempotency_key)
    values (
        v_user, p_expected_snapshot_version, null,
        p_expected_course_digest, p_changes, v_digest, p_rules_version,
        p_from, p_through, 'proposed', now() + interval '24 hours',
        p_buffer_minutes, p_risk_summary, p_idempotency_key)
    returning * into v_proposal;

    return jsonb_build_object('ok', true, 'replayed', false,
        'proposal', to_jsonb(v_proposal));
exception when unique_violation then
    -- 并发重放
    select * into v_existing
      from public.agent_plan_proposals
     where user_id = v_user and idempotency_key = p_idempotency_key
     limit 1;
    return jsonb_build_object('ok', true, 'replayed', true,
        'proposal', to_jsonb(v_existing));
end;
$$;

-- =====================================================================
-- 函数 2：request_plan_approval（用户 JWT；幂等）
-- =====================================================================
create or replace function public.request_plan_approval(
    p_proposal_id uuid,
    p_idempotency_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user uuid := auth.uid();
    v_proposal public.agent_plan_proposals%rowtype;
    v_approval public.agent_plan_approvals%rowtype;
begin
    if v_user is null then
        return jsonb_build_object('ok', false, 'code', 'AUTH_REQUIRED');
    end if;

    select * into v_proposal
      from public.agent_plan_proposals
     where id = p_proposal_id and user_id = v_user
     limit 1;
    if not found then
        return jsonb_build_object('ok', false, 'code', 'PROPOSAL_NOT_FOUND');
    end if;
    if v_proposal.status <> 'proposed' then
        return jsonb_build_object('ok', false, 'code', 'PROPOSAL_NOT_ELIGIBLE');
    end if;
    if now() >= v_proposal.expires_at then
        update public.agent_plan_proposals
           set status = 'expired'
         where id = v_proposal.id and status = 'proposed';
        return jsonb_build_object('ok', false, 'code', 'PROPOSAL_EXPIRED');
    end if;

    -- 幂等重放
    select * into v_approval
      from public.agent_plan_approvals
     where proposal_id = p_proposal_id
       and request_idempotency_key = p_idempotency_key
     limit 1;
    if found then
        return jsonb_build_object('ok', true, 'replayed', true,
            'approval_id', v_approval.id, 'proposal_id', v_proposal.id,
            'status', v_approval.status, 'expires_at', v_approval.expires_at);
    end if;

    insert into public.agent_plan_approvals (
        proposal_id, user_id, status, token_digest,
        request_idempotency_key, expires_at)
    values (
        v_proposal.id, v_user, 'pending', null,
        p_idempotency_key, now() + interval '30 minutes')
    returning * into v_approval;

    return jsonb_build_object('ok', true, 'replayed', false,
        'approval_id', v_approval.id, 'proposal_id', v_proposal.id,
        'status', v_approval.status, 'expires_at', v_approval.expires_at);
end;
$$;

-- =====================================================================
-- 函数 3：bind_plan_approval_token（用户 JWT；一次性绑定）
-- =====================================================================
create or replace function public.bind_plan_approval_token(
    p_approval_id uuid,
    p_token_digest text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_user uuid := auth.uid();
    v_approval public.agent_plan_approvals%rowtype;
begin
    if v_user is null then
        return jsonb_build_object('ok', false, 'code', 'AUTH_REQUIRED');
    end if;
    if p_token_digest is null or p_token_digest !~ '^[0-9a-f]{64}$' then
        return jsonb_build_object('ok', false, 'code', 'INVALID_TOKEN_DIGEST');
    end if;

    select * into v_approval
      from public.agent_plan_approvals
     where id = p_approval_id and user_id = v_user
     limit 1;
    if not found then
        return jsonb_build_object('ok', false, 'code', 'APPROVAL_NOT_FOUND');
    end if;
    if v_approval.status <> 'pending' then
        return jsonb_build_object('ok', false, 'code', 'APPROVAL_NOT_PENDING');
    end if;
    if now() >= v_approval.expires_at then
        update public.agent_plan_approvals set status = 'expired'
         where id = v_approval.id and status = 'pending';
        return jsonb_build_object('ok', false, 'code', 'APPROVAL_EXPIRED');
    end if;

    if v_approval.token_digest is null then
        update public.agent_plan_approvals set token_digest = p_token_digest
         where id = v_approval.id and token_digest is null
        returning * into v_approval;
        if not found then
            return jsonb_build_object('ok', false, 'code', 'TOKEN_ALREADY_BOUND');
        end if;
        return jsonb_build_object('ok', true);
    elsif v_approval.token_digest = p_token_digest then
        return jsonb_build_object('ok', true);
    else
        return jsonb_build_object('ok', false, 'code', 'TOKEN_ALREADY_BOUND');
    end if;
end;
$$;

-- =====================================================================
-- 函数 4：get_plan_approval_preview（公开；token_digest 门禁）
-- =====================================================================
create or replace function public.get_plan_approval_preview(
    p_approval_id uuid,
    p_token_digest text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_approval public.agent_plan_approvals%rowtype;
    v_proposal public.agent_plan_proposals%rowtype;
begin
    select * into v_approval
      from public.agent_plan_approvals
     where id = p_approval_id and token_digest = p_token_digest
     limit 1;
    if not found or v_approval.status <> 'pending' or now() >= v_approval.expires_at then
        return jsonb_build_object('ok', false, 'code', 'APPROVAL_UNAVAILABLE');
    end if;

    select * into v_proposal
      from public.agent_plan_proposals
     where id = v_approval.proposal_id
     limit 1;
    if not found or v_proposal.status <> 'proposed' or now() >= v_proposal.expires_at then
        return jsonb_build_object('ok', false, 'code', 'APPROVAL_UNAVAILABLE');
    end if;

    return jsonb_build_object(
        'ok', true,
        'proposal_id', v_proposal.id,
        'user_id', v_proposal.user_id,
        'status', v_approval.status,
        'expires_at', v_approval.expires_at,
        'starts_on', v_proposal.starts_on,
        'ends_on', v_proposal.ends_on,
        'changes', v_proposal.changes,
        'risk_summary', v_proposal.risk_summary,
        'buffer_minutes', v_proposal.buffer_minutes);
end;
$$;

-- =====================================================================
-- 函数 5：apply_approved_plan（公开；token_digest 门禁；原子幂等落盘）
-- apply = 新建 task_plan_versions(applied) + task_time_blocks + 提案标记 applied
-- =====================================================================
create or replace function public.apply_approved_plan(
    p_approval_id uuid,
    p_token_digest text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_approval public.agent_plan_approvals%rowtype;
    v_proposal public.agent_plan_proposals%rowtype;
    v_version public.task_plan_versions%rowtype;
    v_rev integer;
    v_block jsonb;
begin
    select * into v_approval
      from public.agent_plan_approvals
     where id = p_approval_id and token_digest = p_token_digest
     for update;
    if not found then
        return jsonb_build_object('ok', false, 'code', 'APPROVAL_UNAVAILABLE');
    end if;
    if v_approval.status = 'approved' then
        select * into v_proposal from public.agent_plan_proposals
         where id = v_approval.proposal_id limit 1;
        if v_proposal.status = 'applied' then
            return jsonb_build_object('ok', true, 'status', 'applied',
                'replayed', true, 'apply_result', v_proposal.apply_result);
        end if;
        return jsonb_build_object('ok', false, 'code', 'APPLY_STATE_INVALID');
    end if;
    if v_approval.status <> 'pending' or now() >= v_approval.expires_at then
        return jsonb_build_object('ok', false, 'code', 'APPROVAL_UNAVAILABLE');
    end if;

    select * into v_proposal from public.agent_plan_proposals
     where id = v_approval.proposal_id for update;
    if not found or v_proposal.status <> 'proposed' then
        return jsonb_build_object('ok', false, 'code', 'PROPOSAL_NOT_ELIGIBLE');
    end if;
    if now() >= v_proposal.expires_at then
        update public.agent_plan_proposals set status='expired' where id = v_proposal.id;
        return jsonb_build_object('ok', false, 'code', 'PROPOSAL_EXPIRED');
    end if;

    update public.agent_plan_approvals
       set status = 'approved', decided_at = now()
     where id = v_approval.id;

    select coalesce(max(revision), 0) + 1 into v_rev
      from public.task_plan_versions where user_id = v_proposal.user_id;

    insert into public.task_plan_versions (
        user_id, revision, source_snapshot_version,
        starts_on, ends_on, status, applied_at)
    values (
        v_proposal.user_id, v_rev, v_proposal.source_snapshot_version,
        v_proposal.starts_on, v_proposal.ends_on, 'applied', now())
    returning * into v_version;

    for v_block in select jsonb_array_elements(v_proposal.changes)
    loop
        insert into public.task_time_blocks (
            user_id, plan_version_id, task_id, starts_at, ends_at, planned_seconds)
        values (
            v_proposal.user_id, v_version.id,
            (v_block->>'task_id')::uuid,
            (v_block->>'starts_at')::timestamptz,
            (v_block->>'ends_at')::timestamptz,
            (v_block->>'planned_seconds')::integer);
    end loop;

    update public.agent_plan_proposals
       set status = 'applied', applied_at = now(),
           apply_result = jsonb_build_object(
               'revision', v_rev, 'plan_version_id', v_version.id,
               'blocks', jsonb_array_length(v_proposal.changes),
               'applied_at', now())
     where id = v_proposal.id;

    return jsonb_build_object('ok', true, 'status', 'applied', 'replayed', false,
        'plan_version_id', v_version.id, 'revision', v_rev);
end;
$$;

-- =====================================================================
-- 函数 6：reject_plan_proposal（公开；token_digest 门禁；幂等）
-- =====================================================================
create or replace function public.reject_plan_proposal(
    p_approval_id uuid,
    p_token_digest text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_approval public.agent_plan_approvals%rowtype;
begin
    select * into v_approval
      from public.agent_plan_approvals
     where id = p_approval_id and token_digest = p_token_digest
     for update;
    if not found then
        return jsonb_build_object('ok', false, 'code', 'APPROVAL_UNAVAILABLE');
    end if;
    if v_approval.status = 'rejected' then
        return jsonb_build_object('ok', true, 'status', 'rejected', 'replayed', true);
    end if;
    if v_approval.status <> 'pending' or now() >= v_approval.expires_at then
        return jsonb_build_object('ok', false, 'code', 'APPROVAL_UNAVAILABLE');
    end if;

    update public.agent_plan_approvals
       set status = 'rejected', decided_at = now()
     where id = v_approval.id;
    update public.agent_plan_proposals
       set status = 'rejected', decided_at = now()
     where id = v_approval.proposal_id and status = 'proposed';

    return jsonb_build_object('ok', true, 'status', 'rejected', 'replayed', false);
end;
$$;

-- ---------- 执行权限 ----------
revoke all on function public.create_plan_proposal(date,date,text,text,text,text,jsonb,jsonb,integer) from public;
revoke all on function public.request_plan_approval(uuid,text) from public;
revoke all on function public.bind_plan_approval_token(uuid,text) from public;
revoke all on function public.get_plan_approval_preview(uuid,text) from public;
revoke all on function public.apply_approved_plan(uuid,text) from public;
revoke all on function public.reject_plan_proposal(uuid,text) from public;

grant execute on function public.create_plan_proposal(date,date,text,text,text,text,jsonb,jsonb,integer) to authenticated;
grant execute on function public.request_plan_approval(uuid,text) to authenticated;
grant execute on function public.bind_plan_approval_token(uuid,text) to authenticated;

-- 公开（审批 URL 页面经 PostgREST anon 调用，token_digest 即门禁）
grant execute on function public.get_plan_approval_preview(uuid,text) to anon, authenticated;
grant execute on function public.apply_approved_plan(uuid,text) to anon, authenticated;
grant execute on function public.reject_plan_proposal(uuid,text) to anon, authenticated;
