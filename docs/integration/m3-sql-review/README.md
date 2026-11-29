# 迁移审查入口

审批链的正式迁移已随 PR #23 合入 `main`。验证审批链时使用 `supabase/migrations` 下的同编号脚本。

- [审批链正式迁移](../../../supabase/migrations/202611230003_approval_chain_v1.sql)
- [审批链正式回滚](../../../supabase/migrations/rollback/202611230003_approval_chain_v1_rollback.sql)
- [迁移顺序和隔离库复验](../../../supabase/migrations/MIGRATION_ORDER.md)

本目录留存任务 occurrence 快照的独立审查脚本。其执行状态与审批链迁移分别验收。

- [任务 occurrence 快照审查稿](forward/202611230005_task_occurrence_snapshots.sql)
- [任务 occurrence 快照回滚稿](rollback/202611230006_task_occurrence_snapshots_rollback.sql)
