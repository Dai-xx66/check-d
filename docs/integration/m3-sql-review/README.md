# 迁移审查入口

审批链的正式迁移已随 PR #23 合入 `main`。验证审批链时使用 `supabase/migrations` 下的同编号脚本。

- [审批链正式迁移](../../../supabase/migrations/202611230003_approval_chain_v1.sql)
- [审批链正式回滚](../../../supabase/migrations/rollback/202611230003_approval_chain_v1_rollback.sql)
- [迁移顺序和隔离库复验](../../../supabase/migrations/MIGRATION_ORDER.md)

合并候选的 [schema 预检](../../../tools/m1-context/isolated/preflight_schema_drift.sql) 从完整迁移生成，覆盖课程快照、设备水位、用户数据版本和智能体额度表。隔离 PostgreSQL 上的 [前滚、回滚与再前滚](../../../tools/m1-context/isolated/run_rollback_roundtrip.py) 验收通过 7 项。

本目录留存任务 occurrence 快照的独立审查脚本。其执行状态与审批链迁移分别验收。

- [任务 occurrence 快照审查稿](forward/202611230005_task_occurrence_snapshots.sql)
- [任务 occurrence 快照回滚稿](rollback/202611230006_task_occurrence_snapshots_rollback.sql)
