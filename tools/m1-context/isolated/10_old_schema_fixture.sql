-- 模拟「旧 schema」：四张审批链表已存在，但缺列、默认值不符
-- 依据：M3 报告的 checkd-verify 漂移（缺 request_idempotency_key、手工补 token_digest /
--       source_snapshot_version、created_at 默认值不符）
create table public.agent_plan_proposals (
    id                       uuid primary key default gen_random_uuid(),
    user_id                  uuid not null references auth.users(id) on delete cascade,
    source_snapshot_version  text not null,
    course_occurrence_digest text not null,
    changes                  jsonb not null,
    change_digest            text not null,
    rules_version            text not null,
    starts_on                date not null,
    ends_on                  date not null,
    status                   text not null default 'proposed',
    expires_at               timestamptz not null,
    created_at               timestamptz default now(),
    decided_at               timestamptz,
    applied_at               timestamptz,
    idempotency_key          text not null
);

create table public.agent_plan_approvals (
    id           uuid primary key default gen_random_uuid(),
    proposal_id  uuid not null references public.agent_plan_proposals(id) on delete cascade,
    user_id      uuid not null references auth.users(id) on delete cascade,
    status       text not null default 'pending',
    expires_at   timestamptz not null,
    created_at   timestamptz,
    decided_at   timestamptz
);

create table public.task_plan_versions (
    id                      uuid primary key default gen_random_uuid(),
    user_id                 uuid not null references auth.users(id) on delete cascade,
    revision                integer,
    source_snapshot_version text,
    starts_on               date not null,
    ends_on                 date not null,
    status                  text not null default 'applied',
    created_at              timestamptz,
    applied_at              timestamptz
);

create table public.task_time_blocks (
    id               uuid primary key default gen_random_uuid(),
    user_id          uuid not null references auth.users(id) on delete cascade,
    plan_version_id  uuid not null references public.task_plan_versions(id) on delete cascade,
    task_id          uuid not null,
    starts_at        timestamptz not null,
    ends_at          timestamptz not null,
    planned_seconds  integer not null,
    created_at       timestamptz default now()
);

-- 旧数据：用来验证「加列后可空」「有默认值的能回填」
insert into auth.users (id, email) values
  ('99999999-9999-9999-9999-999999999999', 'legacy@test.local');

insert into public.agent_plan_proposals
  (user_id, source_snapshot_version, course_occurrence_digest, changes, change_digest,
   rules_version, starts_on, ends_on, expires_at, created_at, idempotency_key)
values
  ('99999999-9999-9999-9999-999999999999', 'v-legacy', 'digest-legacy', '[]'::jsonb, 'cd',
   'r1', '2026-11-20', '2026-11-27', now() + interval '1 day', null, 'legacy-key');

-- 旧行：revision 有值（老数据本来就有），created_at 为 null（默认值不符的现场）
insert into public.task_plan_versions
  (user_id, revision, source_snapshot_version, starts_on, ends_on, created_at)
values
  ('99999999-9999-9999-9999-999999999999', 7, 'v-legacy', '2026-11-20', '2026-11-27', null);
