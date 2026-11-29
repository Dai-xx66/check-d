-- M0 2026-11-29 14:14 冻结口径第 2 项：临时计时显式标记
--
-- 为什么要加列而不是靠 tag 判断：tag 是用户自己命名的，语义不稳定；
-- 用 tag 猜「是不是临时计时」等于把统计口径押在用户的命名习惯上。
--
-- 规则（照 M0 口径）：
--   · 默认 false；普通计时 false；只有明确创建的临时计时才是 true
--   · 既有记录一律 false —— 不按 tag 猜、不批量改写历史
--
-- 幂等：add column if not exists，可重复执行。
-- 归属：列建在既有表 timer_sessions 上，但只加列、不改既有列语义、不动任何数据。

begin;

alter table public.timer_sessions
  add column if not exists is_temporary boolean not null default false;

comment on column public.timer_sessions.is_temporary is
  'M0 2026-11-29 冻结：仅明确创建的临时计时为 true；历史记录一律 false，不按 tag 回溯推断。';

commit;
