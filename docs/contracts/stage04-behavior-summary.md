# Stage 04 BehaviorSummary 客户端契约

本契约记录 M2 提供给评分适配层的实际载荷和统计口径。实现基线为 `bc4427329e4d2154c88eb385d33420d11d740004`。PR #24 已发布头 `d394c97cbff7987adbc35a4f11b8a28b0861834f` 提供相同的 JSON 结构和计算公式。`bc44273` 增加了同步进来的 `is_temporary=true` 会话识别。正式集成按实际复核通过的提交固定依赖。

## 入口与环境

| 位置 | 接口 |
|---|---|
| [行为摘要模型](../../lib/features/agent/domain/agent_behavior.dart) | `AgentBehaviorSummary.toJson()` 是字段名和枚举值的来源，`summarizeAgentBehavior(facts, asOf:)` 执行纯聚合 |
| [本机事实仓库](../../lib/features/agent/data/agent_behavior_repository.dart) | `AgentBehaviorRepository.load()` 单次读取当前账号的 SQLite，`watch()` 在关联表变动时重算。读前读后均检查账号 |
| [智能体仓库](../../lib/features/agent/data/agent_repository.dart) | `AgentRepository.watchBehaviorSummary()` 暴露前述流 |
| [Riverpod 入口](../../lib/features/agent/application/agent_providers.dart) | `agentBehaviorSummaryProvider` 为当前账号提供 `StreamProvider.autoDispose<AgentBehaviorSummary>` |
| [当前 UI 消费方](../../lib/features/agent/presentation/agent_behavior_card.dart) | 智能体「目标与资料」中的学习行为卡片 |

`BehaviorSummary` 当前在 Flutter 本机读取。`AgentRepository.buildContext()`、模型网关和 `AgentScheduleEngine` 现有入口未接入这个摘要。M0 的适配层以摘要输出为读取边界，排程动作沿用 `prepareProposal` 和确认后的 `applyProposal`。M1 的 ContextSnapshot 与 M2 的 BehaviorSummary 分别提供日程上下文和实测行为数据。当前契约没有云端 BehaviorSummary RPC 及独立 `schema_version` 字段。

## JSON 字段

下表字段均由 `toJson()` 输出。可空字段也保留键名。计数使用 JSON 整数，分钟估计和占比使用 JSON 数值。

| 顶层字段 | 类型 | 含义 |
|---|---|---|
| `from`, `through` | ISO 8601 UTC 字符串 | 滚动窗口两端，均包含。`through` 是读取时钟，`from = through - 28 × 24h` |
| `timezone` | 字符串 | 固定为 `Asia/Shanghai`，用于理解分桶 |
| `sample_count` | 整数 | 三类有效去重事实之和 |
| `focus_sample_count` | 整数 | 仅计时事实的有效去重样本量，分位数和置信度的门槛均用它 |
| `completed_count`, `reschedule_count` | 整数 | 完成事实数、当前有效改时记录数 |
| `duration_estimate_minutes` | 数值或 `null` | 总体 P50，单位分钟 |
| `duration_p90_minutes` | 数值或 `null` | 总体 P90，单位分钟 |
| `confidence` | `unknown`、`low`、`medium` | 总体计时样本置信度 |
| `slots` | 对象 | `night`、`morning`、`afternoon`、`evening` 四个分组都存在 |
| `categories` | 对象 | `recurring`、`oneTime`、`adHoc` 三个分组都存在 |
| `slot_scores` | 对象 | 四个时段各给一个 0 至 1 的秒数占比或 `null` |
| `reasons` | 字符串数组 | 按下节顺序返回本次成立的原因代码 |

`slots.*` 和 `categories.*` 均输出 `focus_seconds`、`focus_samples`、`completion_count`、`reschedule_count` 四个整数字段，以及可空的 `duration_estimate_minutes`、`duration_p90_minutes`。分组内用 `completion_count`，顶层用 `completed_count`。实际秒数合计位于分组，汇总可加总任一维度的各组。

## 计算口径

- 时间窗口以 UTC 算滚动 28 天。时段分桶使用北京时间 UTC+08:00 的事实发生时刻，四段依次为 `[00:00, 06:00)`、`[06:00, 12:00)`、`[12:00, 18:00)`、`[18:00, 24:00)`。每条计时的全部秒数归入其开始时段，跨桶时保持一条样本。
- 去重键为 `(事实类型, trim 后的 ID)`。同键取发生时刻较晚的一条。同一时刻的计时冲突取较短正时长，仍相同则用类别枚举顺序 `recurring`、`oneTime`、`adHoc`。空 ID、窗口外事实、缺失或非正的计时秒数会被过滤。
- **P50** 从 3 条有效计时开始计算。按秒数升序排序，奇数取中间值，偶数取中间两值的平均，再转换为分钟。
- **P90** 从 10 条有效计时开始计算。取第 `ceil(0.9 × n)` 个有序样本，秩从 1 起算。实现用 `n - floor(n / 10)` 求秩。P50/P90 转为浮点分钟，无额外取整。
- 全局置信度按有效计时条数判定，0–2 为 `unknown`，3–7 为 `low`，8 及以上为 `medium`。每组各自判断 P50 与 P90 的门槛。8 或 9 条样本时允许置信度为 `medium` 且 P90 为 `null`。
- 总体少于 3 条有效计时时，四个 `slot_scores` 都为 `null`。达到门槛后，每项等于该时段实测秒数除以总实测秒数。某时段没有样本时，该时段占比为 `0`。
- `reasons` 顺序依次为 `no_observations`（没有有效事实）、`insufficient_focus_samples` 或 `recorded_focus_median`（由计时样本是否达到 3 决定）、`explicit_completions`（有完成事实）、`observed_reschedules`（有改时记录）。只输出满足条件的项。

## 事实来源与历史数据

| 事实 | SQLite 来源与纳入条件 | 发生时间 |
|---|---|---|
| 普通专注 | `TimerSessionRecords`，当前账号，任务类别为周期或单次事项，状态为 `finished` 或 `paused`，存在结束时刻，`isTemporary=false` | `startedAt` |
| 显式临时会话 | 同一会话来源和校验，`isTemporary=true`，归入 `adHoc` | `startedAt` |
| 本机临时计时 | `AdHocTimerIntervalRecords` 关联同账号且未删除的 `AdHocTimerRecords`。以有效已结束间隔为单位，归入 `adHoc` | 间隔 `startedAt` |
| 周期事项完成 | `TaskCompletionRecords` 的成功记录，`exclusionReason IS NULL`，且归属周期任务 | `completedAt` |
| 单次事项完成 | `OneTimeReminderRecords.completedAt`，关联单次事项 | `completedAt` |
| 改时 | `DailyItemOverrideRecords` 当前未删除的 `reschedule` 记录，事项类型与任务类别一致 | `updatedAt` |

有效实测计时必须满足 `end <= through`、`durationSeconds > 0`、`durationSeconds <= end - start`。异常历史事实原样保留在数据库，并在摘要读取侧排除。偏好值的 5–480 / 0–120 分钟边界仅用于偏好配置，不约束有效实测记录。课程时段、模型推测、计划时长、自报和完成事实不进入计时样本。同步临时会话与本机临时间隔具有不同来源 ID，当前跨来源没有同一事实关联键。聚合输入应每个已知事实只提供一份来源记录。

## 缺失数据与适配

- 无观测时，计数为 0、估计和时段占比为 `null`、置信度为 `unknown`。样本不足时仍提供实际计数和分组秒数，估计保持 `null`。
- 适配层使用数值 `0` 表示可计算的零占比，用 `null` 或缺失输入表示该信号不可用。来源不可用或账号校验失败时，生产者报错，调用方须走未知或资料不足的分支。
- 该摘要输出聚合值、枚举和原因代码。适配层以完整秒数或分钟数做运算，展示层可以单独格式化。

## 验证入口

```powershell
flutter test --no-pub test/agent_behavior_test.dart test/agent_behavior_repository_test.dart test/agent_behavior_card_test.dart
```

- 本次定向运行 13 项通过。[聚合测试](../../test/agent_behavior_test.dart) 覆盖 UTC 两端、北京时间分桶、去重、P50、P90、置信度、低样本和完整空载荷序列化。
- [事实读取测试](../../test/agent_behavior_repository_test.dart) 覆盖账号限制、本机间隔和显式临时会话、异常时长保留并排除、停止读取时的状态边界。
- [界面测试](../../test/agent_behavior_card_test.dart) 覆盖 390 与 1280 像素布局、展开状态和缺实测时的显示。
- `bc44273` 本机全量 Flutter 492 项及 Web 构建已通过。此处的摘要验收范围为 Dart 聚合、SQLite 事实仓库和 Flutter 界面。正式评分、审批接入和端到端联调由 M0 按最终集成提交验收。
