# Stage 04 客户端冻结补充

依据 M0 2026-11-29 22:14 的冻结口径，补充 [Stage 04 共享契约](stage04-shared-contract-v1-freeze.md) 的客户端读写、计时事实来源和时长估计。M1 的服务端字段与迁移以 [PR #23](https://github.com/Dai-xx66/check-d/pull/23) 中 `5a5085ad42be8c6fa6de8404b7f1f294025b686d` 的实现为当前对接依据。

## 偏好生命周期

| 业务状态 `preference_status` | 判定 | 客户端处理 |
|---|---|---|
| `unset` | 无存储行，或旧空画像缺少明确清空证据 | 显示尚未设置。无行写入的预期版本为 0。已有旧行保留读取的版本 |
| `active` | 已保存的有效偏好，有效旧用户偏好延续此状态 | 已确认且通过校验的值可供调度使用。未确认草稿保留供核对 |
| `cleared` | 用户明确清空，保留业务状态和空画像 | 显示已清空，保留服务端确认信息和数据版本。用户确认后可重新设置 |

- RPC `status` 继续表示请求结果 `absent`、`unconfirmed`、`ok`，与业务状态分开读取。无行返回 `status: "absent"`、`preference_status: "unset"` 和 `data_version: 0`。`schema_version` 在 M1 这版 RPC 中仍为 1。
- 提交时 `p_profile.status` 使用 `active` 或 `cleared`。提交 `unset` 会被拒绝。确认清空提交空时段与两项 `null` 时长，沿用原有确认和 `p_expected_version` 检查。成功后保留一行并递增 `data_version`。冲突后重读再确认。
- 旧 RPC 未提供 `preference_status` 时，原来的读取结果仍可解析。确认时间、数据版本、单独的空数组均不足以证明用户明确清空。三项偏好同时为空才视为空画像。显式休息 0 分钟应按合法设置保留。当前 M1 迁移仅用非空时段回填旧行状态，只有合法时长的旧画像需在联调中核对回填。

## 新写入和历史原值

| 偏好字段 | 新写入合法范围，含端点 |
|---|---|
| `start_minute` | 0–1439，从当地当日 00:00 起算 |
| `end_minute` | 1–1440，须大于 `start_minute` |
| `focus_minutes` | 5–480 或 `null` |
| `break_minutes` | 0–120 或 `null` |

- 新写入任何偏好值越界即拒绝本次提交，保留待修正输入。修正后经用户确认再提交。时段仍最多 32 条。禁止将越界值裁到边界、截断时段或补默认值。
- 历史配置保留原值并判定字段有效性。M1 的新 GET 保留原始 `preferred_slots`，用 `usable_slots` 和 `invalid_slots` 承载时段分组。`focus_minutes` 和 `break_minutes` 仍返回原值，由客户端检查各自范围。可用画像只包含有效字段。编辑器保留历史内容供核对，修正前拒绝提交非法值。

## 临时计时与耗时估计

统计适配层使用 [BehaviorSummary 客户端契约](stage04-behavior-summary.md) 中的字段名、样本门槛和缺失数据规则。

- 服务端 `timer_sessions.is_temporary` 为 `boolean NOT NULL DEFAULT FALSE`。普通计时和历史无标记的会话为 `false`。仅在写入方明确记录为临时计时时使用 `true`。会话标签、任务名、计划时长和完成事件均不能用于推断临时计时。
- `is_temporary: true` 的有效实测事实须属于当前账号。同步保留现有的 `task_id` 外键，行为摘要将这类会话归入临时计时，总体专注时长计入，同一会话不参与其关联任务的计时状态、进度或完成。本机临时计时读取 `adHocTimerIntervalRecords`，按 `timerId` 关联当前账号未删除的 `adHocTimerRecords`。每个有效结束间隔形成一个 `adHoc` 事实。后续若会话与本机间隔同时表示同一事实，须去重。缺少等价服务端临时计时事实时，估计保持 `unknown` 和可空字段 `null`。
- P50/P90 只纳入已结束且结束时间不晚于读取时钟的计时事实。实测时长须大于 0 且不超过起止时刻的时间差。偏好范围只约束画像配置。历史越界偏好留在原始配置中，排除在可用画像之外，且所有偏好值都不进入事实耗时样本。合格的实际时长继续计入，即使实测分钟数落在偏好范围之外。客户端 P50 和 P90 的最低样本量分别为 3 和 10，样本不足时对应估计为 `null`。

## 验收与合并

- 本机计时来源与历史配置保留分别见 [行为仓库测试](../../test/agent_behavior_repository_test.dart)、[行为摘要测试](../../test/agent_behavior_test.dart)和 [偏好存储测试](../../test/agent_preferences_storage_test.dart)。旧偏好清空与并发版本见 [RPC 定向测试](../../test/agent_preference_rpc_test.dart)和 [隔离 Auth/REST 验收](../../tool/agent/stage04_preference_live_test.dart)。旧 RPC 验收覆盖它自身的载荷。
- M1 的报告给出隔离 PostgreSQL 的 42 项行为验证，并将偏好三态、`is_temporary` 表列和历史时段分组记为隔离库通过。M2 在旧偏好迁移基础上升级至 `5a5085ad` 进行隔离核对，确认旧记录的三条原始时段仍在，其中一条可用、两条无效。仅设置专注 25 分钟和休息 0 分钟的旧行保留原值，生命周期回填为 `unset`，需由 M1 核对该回填与「有效旧偏好」的口径。
- 该隔离环境中的真实 GoTrue Auth 和 PostgREST 通过 [Flutter 偏好联调](../../tool/agent/stage04_preference_live_test.dart)，两个临时账号分别登录，验证无行与清空的区别、版本冲突后重读、确认清空的回执与回读以及账号隔离。计时标记的本机迁移和同步桩分别见 [数据库测试](../../test/database_test.dart)、[下载同步测试](../../test/sync_download_service_test.dart)、[上传同步测试](../../test/sync_upload_service_test.dart)。
- `timer_sessions` 已有的未结束会话唯一索引按账号和任务约束，没有按临时标记拆分。同一任务并行的普通计时和临时计时若都由云端写入 `timer_sessions`，需先确认服务端约束。本机临时计时保持独立数据路径。正式库验收另行记录。
- PR #23 与 PR #24 均修改正式共享契约。合并时保留 M1 的冻结章节与 SQL 引用，以及本页的客户端证据链接。验收报告按执行过的头提交和环境记录。
