# Stage 04 共享契约 v1 · 冻结候选（M1 主责）

| 项 | 值 |
|---|---|
| 版本 | v1-freeze-candidate（2026-11-26） |
| 主责 | M1（数据结构 / 存储契约） |
| 待确认 | M2（画像与事件语义、客户端消费）、M3（服务端约束与端到端验收）、M0（拍板冻结） |
| 状态 | **契约冻结候选**。偏好 RPC 已通过本机隔离 Auth/REST 验收，正式环境与整套迁移的验收状态见 §8 |
| 对应 | 任务书 §6 共享协议 v1；M0 11-26 14:35 联合收口任务单第二节 |

## 0. 怎么读

M0 于 2026-11-29 22:14 冻结的业务状态、临时计时和历史值口径见 [Stage 04 客户端冻结补充](stage04-shared-contract-v1-client-freeze.md)。本文的旧 RPC 示例与测试结果对应原偏好迁移，新增服务端字段以 M1 的冻结实现为准。

- **M0**：读 §1（偏好映射）、§2（版本）、§3（授权）——这三节是要你拍板的。
- **M2**：读 §1、§3（你的写入路径要改）、§4（事件存储约束）、§7（变更流程）。
- **M3**：读 §3（权限矩阵）、§8（验证状态，写报告时按这个强度引用）。
- Python 参考实现、本机隔离 Auth/REST 和托管环境是各自独立的验收范围，见 §8。

## 1. PreferenceProfile

### 1.1 结构

```jsonc
{
  "preferred_slots": [
    { "weekday": 1,      "start_minute": 1140, "end_minute": 1260 },  // 周一
    { "weekday": null,   "start_minute": 540,  "end_minute": 660  }   // 每日默认
  ],
  "focus_minutes": 25,        // 可空
  "break_minutes": 5,         // 可空
  "source": "explicit",       // explicit | inferred
  "confirm": true             // 仅写入时使用，不落库
}
```

### 1.2 `preferred_slots` 的映射规则（冻结口径）

**规则 1：`weekday` 允许缺省或 `null`，含义是「每日默认」。**

- `weekday` ∈ 1..7（1=周一，与 `course_schedule_rules.weekday` 的 isodow 一致）。
- `weekday` 缺省与 `weekday: null` 解析为同一每日默认规则。RPC 保留传入的 JSON 形式，客户端读取时兼容两种形式。
- 这条是为了兼容 M2 的「未指定 weekday 即每日偏好」：M2 不需要把每日偏好复制成 7 条。

**规则 2：显式 `weekday` 覆盖每日默认，不是叠加。**

某天 `d` 生效的时段 = 存在 `weekday == d` 的条目 ? 只用这些条目 : 用 `weekday is null` 的条目。

为什么不是叠加：叠加会让「周末不要按工作日的偏好排」这种需求无法表达，用户也没法用一条显式设置排除某天的默认偏好。

**规则 3：不做语义归一化，存什么样读什么样。**

`[{weekday: null, 19:00–21:00}]` 与 `[{weekday: 1..7 各一条, 19:00–21:00}]` 在**解析结果**上等价，
但存储必须保持原样、不互转。互转会丢掉「用户逐日设置过」这个事实，而这份事实在未来做逐日微调时是必要的。

已有数据兼容：旧行 `weekday` 全都有值，规则 1 只是放宽而不是改写，**既有行不需要迁移，语义不变**。

**规则 4：同一天允许多段；消费侧算可用窗口前必须合并重叠/相接的段。**

不解合并会重复计算同一段时间。Python 参考实现给 `merge_segments()`。

### 1.3 时长合法范围

| 字段 | 范围 | 越界时 |
|---|---|---|
| `start_minute` | 0–1439（本地日 00:00 起算的分钟） | `INVALID_SLOT_RANGE` |
| `end_minute` | 1–1440 | `INVALID_SLOT_RANGE` |
| 单段时长 `end - start` | > 0 且 ≤ 1440 | `INVALID_SLOT_RANGE` |
| `focus_minutes` | 5–480，可空 | SQL 侧表约束 `23514`；Python 侧 `CHECK_VIOLATION` + field |
| `break_minutes` | 0–120，可空 | 同上 |

**本机历史偏好与 RPC 校验**

- 本机 SQLite 接受专注 1–1440 分钟、休息 0–1440 分钟。历史记录中的专注 1–4 或 481–1440 分钟、休息 121–1440 分钟按原值读取和保存。
- RPC 的专注 5–480 分钟和休息 0–120 分钟均含端点，时段最多 32 条。编辑云端偏好时，值超出范围或时段超限就停止提交并提示用户明确修正，重新确认后才能发送。适配层禁止自动压到边界、截断时段、替换成默认值或提交未修正的旧值。
- 用户明确设置的休息 0 分钟照常保存和传输。时长为 `null` 表示未设置。

实现与回归见 [偏好模型和 RPC 映射](../../lib/features/agent/domain/agent_preferences.dart)、[偏好编辑器](../../lib/features/agent/presentation/agent_preferences_card.dart)和 [本机历史偏好测试](../../test/agent_preferences_storage_test.dart)。

### 1.4 超过 32 条时怎么处理

**硬失败 `TOO_MANY_SLOTS`，不截断。**

理由：截断是静默丢用户偏好，用户以为存上了、实际少了几段，比报错糟得多。32 = 7 天 × 4 段 + 4 条每日默认，足够覆盖真实用例。错误里带原始条数（`detail`），便于客户端提示「你设置得太细了，请合并」。

### 1.5 读取状态和清空

`get_preference_profile()` 以 `status` 区分是否有行及确认状态。调用方保留服务端返回的 `data_version` 作为后续写入的预期版本。

| 状态 | 存储事实 | 客户端处理 |
|---|---|---|
| `absent` | 当前账号没有行，`data_version: 0`，时段为空，来源、时长和确认时间均为 `null` | 显示未设置。首次经用户确认后可用预期版本 0 写入 |
| `unconfirmed` | 已有行，`confirmed_at: null`。来源可为 `inferred`，也可为旧行的 `explicit`。旧行的数据版本可能为 0 | 保留状态与读取版本，仅供核对，调度不采用这些值。用户需另行明确确认要保存的草稿 |
| `ok` | 已有确认行。明确清空后仍为 `ok`，`preferred_slots: []`，两项时长均为 `null` | 空内容显示为已确认的空偏好，保留确认时间和数据版本 |

云端清空通过确认后的 `upsert_preference_profile` 传入 `source: "explicit"`、`confirm: true`、空时段和两项空时长，并使用最近读取的 `p_expected_version`。成功后服务端保留该行、记录确认时间并递增版本。冲突时按 §2 重读后重新核对。本机清空经确认后删除当前账号的 SQLite 偏好记录，本机状态恢复未设置，云端状态及版本仍未知。

下面依次是首次无行、已有未确认旧行和明确清空后的 GET 示例。时间及版本值仅用来说明状态。

```json
[
  {"status":"absent","preferred_slots":[],"focus_minutes":null,"break_minutes":null,
   "source":null,"confirmed_at":null,"schema_version":1,"data_version":0},
  {"status":"unconfirmed","preferred_slots":[],"focus_minutes":25,"break_minutes":0,
   "source":"explicit","confirmed_at":null,"schema_version":1,"data_version":0,
   "updated_at":"2026-11-29T01:00:00Z"},
  {"status":"ok","preferred_slots":[],"focus_minutes":null,"break_minutes":null,
   "source":"explicit","confirmed_at":"2026-11-29T02:00:00Z","schema_version":1,"data_version":2,
   "updated_at":"2026-11-29T02:00:00Z"}
]
```

实现与回归见 [偏好存储迁移](../../supabase/migrations/202611260003_stage04_preference_profiles.sql)、[客户端 RPC](../../lib/features/agent/data/agent_preference_rpc.dart)、[本机偏好仓库](../../lib/features/agent/data/agent_repository.dart)、[偏好 RPC 测试](../../test/agent_preference_rpc_test.dart)和 [回环 Auth/REST 验收](../../tool/agent/stage04_preference_live_test.dart)。

## 2. 版本控制

三个版本号**含义不同，禁止混用**。这是最容易出错的一节。

| 名称 | 含义 | 谁维护 | 递增规则 | 出现位置 |
|---|---|---|---|---|
| `schema_version` | **结构版本**：这段 JSON / 这张表的字段语义 | M1 | 只在字段增删改语义时 +1；当前恒 `1` | 表列 + 每份返回体 |
| `data_version` | **用户数据并发版本**：这一行被改过几次 | 服务端 | 每次成功 upsert +1，首次插入为 1。不存在时返回 0，已有旧行也可能为 0，见 §1.5 | 表列 + 每份返回体 |
| `expected_version` | **调用方的期望版本**：我基于哪一版在改 | 调用方传入 | 不落库 | 仅写入参数 |

**规则**

1. `schema_version` **不随写入递增**。写 100 次它还是 1。看到它变化，说明是结构变更，此时客户端必须重新适配。
2. `data_version` 只由服务端递增。客户端传什么都不影响它，也不能传。
3. `expected_version` 省略（`null`）= 不校验；给定整数 = CAS，与当前 `data_version` 不等则抛 `VERSION_CONFLICT`（SQLSTATE `40001`），`detail` 里带**当前真实版本**，客户端应重读后再写。
4. 首次写入（该账号还没有行）：`expected_version` 必须为 `null` 或 `0`，传其他值同样报 `VERSION_CONFLICT`（`detail=0`）。
5. 并发：SQL 侧对同一 `user_id` 取事务级咨询锁后再比较版本，因此同账号写入被串行化，CAS 成立。Python 参考实现只模拟单线程语义，**不能拿它当并发正确性证明**。

**典型混用错误**（写在这里是为了让评审能直接指着说）：

- 把 `schema_version` 当 ETag 用 → 永远不冲突，等于没有并发保护。
- 把 `data_version` 写进 JSON 返回值以外的地方（比如当结构版本判断兼容性）→ 结构升级时会误判。
- 客户端自己算 `data_version+1` 传上来 → 服务端忽略传入值，只认自己的计数。

### 2.1 系统里有两套版本机制，不可互相冒充（M3 11-26 15:08 指出，成立）

| 机制 | 所在位置 | 当前实际行为 | 是 CAS 吗 |
|---|---|---|---|
| **偏好行版本** | `preference_profiles.data_version` + `expected_version` | 服务端比较版本，不等则抛 `VERSION_CONFLICT` / `40001`；同账号用咨询锁串行化 | **是** |
| **提案快照版本** | `create_plan_proposal` 的 `p_expected_snapshot_version` → 落 `source_snapshot_version` 列 | **只记录，不比较、不抛错**；没有 `40001` | **否** |

两套机制服务不同对象（用户偏好行 vs 调度提案的来源快照），**版本号不可互换、错误码不可套用**。
若第四阶段要求审批链也做乐观锁 CAS，属于契约变更，需单独立项；在那之前，**不得把审批链的 `p_expected_snapshot_version` 描述成「已做并发校验」**。

## 3. 写入授权（唯一路径）

### 3.1 原先的问题

原设计给 `authenticated` 授了表的 `insert` / `update`，RLS 只检查 `auth.uid() = user_id`。
后果：客户端可以直接 `insert ... confirmed_at = now()`，**完全绕过 `upsert_preference_profile()` 里的 `confirm=true` 校验**。
「用户确认后才落库」这条红线就只是函数里的一个摆设。

### 3.2 冻结口径

| 对象 | authenticated | anon | 说明 |
|---|---|---|---|
| `behavior_events` SELECT | ✅ | ❌ | 只能读自己的行（RLS `auth.uid() = user_id`） |
| `behavior_events` INSERT/UPDATE/DELETE | ❌ | ❌ | **不授表级写权限、不建写策略**；唯一写入口见下 |
| `append_behavior_event(jsonb)` | ✅ EXECUTE | ❌ | 事件唯一写入路径（内部校验 `task_id` 归属与幂等） |
| `preference_profiles` SELECT | ✅ | ❌ | 只能读自己的行（RLS） |
| `preference_profiles` INSERT/UPDATE/DELETE | ❌ | ❌ | **不授表级写权限、不建写策略** |
| `upsert_preference_profile(jsonb, integer)` | ✅ EXECUTE | ❌ | **唯一写入路径** |
| `get_preference_profile()` | ✅ EXECUTE | ❌ | 唯一读取路径（带 `status`） |

**两张表共用同一模式**：只建 SELECT 策略、只授 SELECT；写策略（insert/update/delete）一律不建，即使建了也永远不会被触发（表属主 bypass RLS），留着只会误导。

**为什么只靠 RLS 拦不住**：RLS 管的是「哪些行」，不管「怎么写的」。要强制「必须经过确认流程」，只能不给表级写权限，让写操作只能进函数。
**归属由谁保证**：函数是 `security definer`，以属主身份写表；表属主默认 bypass RLS，所以函数内 `v_user := auth.uid()` 才是唯一归属保证。这也正是禁止客户端直写表的原因——直写时归属只由 RLS 决定，而确认流程无人强制。

> **2026-11-26 16:xx 修订记录（M0 审查提出，属实）**：本节表格先写成了「只授 SELECT」，但 0001 migration 当时仍是 `grant select, insert` + insert 策略，文档比 SQL 严，两个文件自相矛盾。
> 已修：0001 与 0003 都改为**只建 SELECT 策略、只授 SELECT**，并用 `drop policy if exists` 清理历史写策略；同时新增静态检查 `test_migration_permissions.py`（14 项）把这条口径钉死，防止再漂移。
> 这类不一致表还没建时没有任何运行时测试能发现，只能靠静态检查。

### 3.3 对 M2 的影响（必须改）

客户端不能再走 PostgREST 直连写表，**必须改调 RPC**：

```sql
select public.upsert_preference_profile(
  '{"confirm": true, "preferred_slots": [...], "focus_minutes": 25}'::jsonb,
  3            -- expected_version，可省略
);
```

这是我方单方面收紧，属于契约变更，按 §7 流程需要 M2 明确确认。若 M2 认为直写表不可替代，请给出「如何在不给表级写权限的前提下直写」的方案，否则以本节为准。

## 4. BehaviorEvent（存储侧约束）

八种 `event_type` 的**语义归属 M2**，本节只写 M1 存储侧的硬约束：

| 约束 | 内容 |
|---|---|
| 幂等键 | `(user_id, event_id)`，主键。同 `event_id` 重提返回 `inserted:false`，不新增行、不报错 |
| 归属 | `user_id` 不接受入参，恒为 `auth.uid()`；`task_id` 非空时必须属于本人，否则 `TASK_NOT_OWNED` |
| 只追加 | 无 `update` / `delete` 授权。事件是事实记录，不允许改写 |
| `source` | `app` / `workbuddy` / `import` / `test`；`test` 必须能与真实数据区分 |
| 枚举越界 | 由表约束拒绝（`23514`），不是自定义码 |
| 时间 | `occurred_at` 带时区，存储原样，不转本地时间 |

**计时事实（对应任务单第二节第 4 项）**
- 专注时长来源为真实计时事实。普通任务使用 `timer_sessions` / `TimerSession`，本机临时计时使用独立的结束间隔，见 §4.2。
- `task_completed` 事件的 `actual_minutes` 只在客户端有实测计时时填写；**没有实测就留 `null`**。
- **禁止**用 `task_completed` 出现这件事反推专注时长，也禁止用「计划时长」填补 `actual_minutes`。
- 这条不是建议：任务书 §8 红线写明「不能让 LLM 伪造完成记录」，推算时长与伪造同性质。

### 4.1 八种 `event_type` 的存储侧期望（待 M2 确认，未落为约束）

语义归属 M2。下表是 **M1 建议的存储侧最小约定**，目的是让采集端与消费端对同一字段有同一套期待。**确认前 SQL 不强制**，只作为对接口径。

| `event_type` | `task_id` | `plan_id` | `planned_minutes` | `actual_minutes` | 备注 |
|---|---|---|---|---|---|
| `plan_accepted` | 可空 | 期望有 | 可空 | 期望 `null` | 用户接受提案 |
| `plan_rejected` | 可空 | 期望有 | 可空 | 期望 `null` | 拒绝；`reason` 建议填 |
| `plan_modified` | 可空 | 期望有 | 可空 | 期望 `null` | 改动后接受 |
| `task_started` | 期望有 | 可空 | 可空 | 期望 `null` | 刚开始，还没有耗时 |
| `task_completed` | 期望有 | 可空 | 可空 | 可空（无实测则 `null`） | 完成 |
| `task_deferred` | 期望有 | 可空 | 可空 | 期望 `null` | 推迟；`reason` 建议填 |
| `preference_confirmed` | 期望 `null` | 可空 | 期望 `null` | 期望 `null` | 偏好确认，与具体任务无关 |
| `manual_note` | 可空 | 可空 | 可空 | 可空 | 自由记录；`reason` 建议填 |

「期望 `null`」不等于「必须 `null`」：SQL 目前只约束枚举与取值范围，**不约束字段间组合**。M2 确认本表后若认为需要强约束，再单独提一次迁移把它落成 `CHECK`——不会悄悄加上去让客户端半夜报错。

### 4.2 临时计时的事实来源

- 客户端摘要按 `timerId` 将 `adHocTimerIntervalRecords` 关联到 `adHocTimerRecords`。计时和间隔均须属于当前账号，所属计时须未删除。样本使用窗口内开始且已结束的间隔，结束时间不得晚于读取时钟，记录的实际时长须大于 0 且不超过结束与开始的时间差。
- 每条符合条件的间隔记录计为一个 `adHoc` 类别的专注事实，使用它自身的开始时间和正时长。普通计时仍归入对应任务类别。客户端通过独立临时计时事实识别 `adHoc`，无需新增 `timer_sessions` 行、类型标记或行为事件枚举。
- 服务端缺少等价临时计时事实时，临时计时相关估计按 `unknown` 处理，现有可空估计字段保留 `null`。不得用普通任务会话、`task_completed`、计划时长、默认值或 0 补齐。

实现与回归见 [行为事实读取](../../lib/features/agent/data/agent_behavior_repository.dart)、[分组及摘要](../../lib/features/agent/domain/agent_behavior.dart)、[行为仓库测试](../../test/agent_behavior_repository_test.dart)和 [行为摘要测试](../../test/agent_behavior_test.dart)。

## 5. ContextSnapshot

字段级映射见 `tools/m1-context/DATA_MAPPING.md`，此处只重申三条冻结口径：

1. **缺失不伪造**：缺数据返回 `null` / `unknown` / `missing` + `blocking.code`，不给默认值。
2. **`status=partial` 时 `free_slots` 只保证「没有课」，不保证「没有任务」**。长周期任务实例由客户端发布，服务端不展开。
   两种「没有实例」不可合并：`TASK_OCCURRENCES_UNAVAILABLE` = 表根本不存在（schema 缺件）；`TASK_OCCURRENCES_MISSING` = 表在但该窗口无发布记录（数据未就绪）。按 M3 11-26 报告，真实库该表已建，故实际会走 `MISSING`。
3. 课程由 M1 展开（`courses` + `course_schedule_rules` + `semesters` 三者可唯一确定），周次 `week_no = (day - first_week_start_date) / 7 + 1`。

## 6. 三态语义（`null` / `unknown` / `missing`）

| 形态 | 例子 | 消费方式 |
|---|---|---|
| `null` | 单次任务的 `estimated_minutes`（`one_time_reminders` 无时长列） | 不计入 `known_minutes`，计入 `unknown_estimate_count` |
| `unknown` | `estimated_status` | 走「未知分支」，**不得当 0** |
| `missing` | `semester.status`、`freshness.task_occurrences` | 触发 `blocking.code`，不得静默回退成空数据 |

`0 分钟` 与 `未知` 是两个不同事实；`空列表` 与 `这张表不存在` 也是两个不同事实。任何一处把它们合并，都会让下游排出「看似合理但违反现实」的计划。

## 7. 变更流程

1. 字段增删或语义变更 → 改本文件 + 同步 `DATA_MAPPING.md` / `ERROR_CODES.md` + 更新固定样例，**同一次提交**。
2. 通知 M2（消费端）与 M3（服务端验证），并在邮件线程里点名哪一节变了。
3. `schema_version` +1，旧样例保留一份，便于回溯。
4. 不接受「各自维护一份契约」。谁发现两份不一致，以本文件为准，并把差异报给 M1。

## 8. 验证状态（写报告时按这个强度引用）

| 项 | 状态 | 依据 |
|---|---|---|
| 偏好校验与解析规则（weekday null / 覆盖 / 不归一化 / 32 上限 / 版本 CAS） | **PASS（Python 层）** | `python -m unittest test_preference_profile -v` → 35 项通过 |
| 快照算法 | **PASS（Python 层）** | `python -m unittest test_context_snapshot -v` → 25 项通过 |
| 权限模式与本文档一致（表级写权限、写策略、DEFINER 加固） | **PASS（静态检查）** | `python -m unittest test_migration_permissions -v` → 14 项通过，含 4 项反向自检 |
| 偏好 RPC 的本机隔离 Auth/REST 验收 | **PASS（偏好迁移范围）** | [回环验收](../../tool/agent/stage04_preference_live_test.dart)覆盖真实登录、并发版本、确认清空与双账号隔离。执行口径见 [客户端验收](../checkd-agent.md#可复验的测试) |
| 三个 migration 能否在正式库执行 | **待正式环境验收** | 11-26 只读探测曾得到 PGRST205。上述本机验收运行范围为偏好迁移 |
| 正式库 RLS 双账号隔离 | **待正式环境验收** | 使用正式部署目标的两个测试账号，分别检查偏好和行为事件的隔离 |
| 正式库表级权限收回是否生效 | **待正式环境验收** | 确认正式部署目标拒绝 `authenticated` 角色直接写表 |

对外验收结论须注明环境和范围。隔离偏好验收可单独复现，正式环境结果由对应部署验收记录确认。

## 9. 待确认清单

| # | 事项 | 谁确认 | 状态 |
|---|---|---|---|
| 1 | `weekday: null` = 每日默认，显式覆盖不叠加、不归一化 | M2 | ⬜ 待确认 |
| 2 | `schema_version` / `data_version` / `expected_version` 三分，`VERSION_CONFLICT` 走 `40001` | M2、M3 | ✅ **M3 已确认**（11-26 15:08，服务端权限契约口径一致；另指出审批链是另一套机制，已补 §2.1）｜M2 ⬜ |
| 3 | 表级 insert/update 收回，写入只走 RPC | M2 | ⬜ 待确认（会改你的写入路径） |
| 4 | 八种 `event_type` 与 M2 采集点一一对应，`test` 来源可区分 | M2 | ⬜ 待确认 |
| 5 | 普通任务与临时计时分别读取真实计时事实，缺少临时计时时保留未知，见 §4.2 | M2、M3 | 已补充客户端语义，待联合审查 |
| 6 | 三个 migration 在隔离库或生产库执行（需 M0 定） | M0 | ⬜ 待定；**M3 建议优先隔离库**（正式库已有她写入的 TEST 数据且无 DELETE 权限，叠加 DDL 风险更高） |
| 7 | §4.1 八种事件与字段组合的期望，确认后是否落为 `CHECK` | M2 | ⬜ 待确认 |


## 10. M0 冻结口径补充（2026-11-29 14:14，v1.1）

这一节是 M0 亲自拍的，**优先级高于本文其他条目**，冲突以本节为准。

### 10.1 偏好生命周期 `preference_profiles.status`

| 值 | 含义 | 何时出现 |
|---|---|---|
| `unset` | 用户尚未设置 | 无行；或迁移前就有空记录且无清空证据 |
| `active` | 存在有效偏好 | 用户保存后 |
| `cleared` | **用户曾主动清空** | 用户主动清空后，行保留、内容清空 |

- 传入 `status` 只接受 `active` / `cleared`；传 `unset` 拒绝（`INVALID_STATUS`）——它的语义是「没有这一行」。
- `cleared` 必须真清空内容（`slots=[]`、`focus/break=null`），否则读取方按内容判断会把 `cleared` 当 `active`。
- 迁移映射：`slots` 非空 → `active`；空记录 → `unset`。**不得**把空记录映射成 `cleared`。

### 10.2 两个 `status` 不可混用

| 字段 | 取值 | 含义 |
|---|---|---|
| `status` | `ok` / `unconfirmed` / `absent` | 读取或写入的**结果**（既有契约，未变） |
| `preference_status` | `unset` / `active` / `cleared` | 偏好**生命周期**（新增） |

合用一个键会让「已清空」被消费端当成「读取成功」。

### 10.3 计时 `is_temporary`

`timer_sessions.is_temporary boolean not null default false`；普通计时 false，只有明确创建的临时计时为 true。
历史记录一律 false，**不按 tag 猜测、不批量改写**。

### 10.4 时长范围与历史异常

合法：`start 0–1439`、`end 1–1440` 且 `end > start`、`focus 5–480`、`break 0–120`。

- 新写入/新修改超范围 → 拒绝，返回可理解的校验错误（`INVALID_SLOT_RANGE` / `CHECK_VIOLATION`），**不静默夹取或截断**。
- 历史超范围 → 原样保留、不删除、不自动修正；读侧分到 `invalid_slots`，不进 `usable_slots`，**不纳入 P50/P90 统计**（统计口径归 M2）。
