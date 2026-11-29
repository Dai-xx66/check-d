# ContextSnapshot 运行时兼容性（给 M0 适配层）

> 读的人：M0 写评分适配层的 agent。作者 M1。
> 一句话：**字段名、类型、可空性、枚举值以下表为准**；不确定就跑校验器，不要照邮件正文猜。

## 一、怎么验（一条命令）

```bash
cd tools/m1-context
python validate_snapshot.py 你的快照.json              # 验你手里的 JSON
python validate_snapshot.py --from-cli fixtures/seed.json   # 现场生成一份再验
python validate_snapshot.py samples/context_snapshot_sample.json   # 基线自检
```

退出码 0 = 兼容；1 = 有 FAIL。输出逐字段指出问题，形如 `workload.known_minutes: 类型应为 int`。
校验器本身有 13 项自测（`test_snapshot_contract.py`），其中 12 项是「改坏一处必须报错」——
所以它不会只会输出 PASS。

## 二、字段表

顶层：

| 字段 | 类型 | 可空 | 说明 |
|---|---|---|---|
| `as_of` | string（ISO8601 带时区） | 否 | 快照生成时刻，UTC |
| `timezone` | string | 否 | **只回显，不参与日期计算**；日期一律按服务端本地日算 |
| `window` | object `{from, through}` | 否 | `YYYY-MM-DD`，跨度 ≤ 31 天 |
| `semester` | object | 否 | `{status, first_week_start_date, total_weeks}`；`status ∈ {ok, missing}`，缺失时后两个为 null |
| `day_window` | object | 否 | `{start_minute, end_minute}`，默认 480–1380（08:00–23:00） |
| `energy_self_report` | int 1–5 | **是** | 用户自报精力；没填就是 null，不是 0 |
| `freshness` | object | 否 | `{overall, semester, task_occurrences, completions}` |
| `status` | string | 否 | `ok` / `partial` / `blocked` |
| `blocking` | array | 否 | 每项 `{code, message}`；空数组表示无阻断 |
| `fixed_events` | array | 否 | 固定课程 |
| `free_slots` | array | 否 | 空闲时段 |
| `tasks` | array | 否 | 窗口内任务 |
| `workload` | object | 否 | `{known_minutes, unknown_estimate_count, open_task_count, status}` |

`fixed_events[]`：`date`(date) `start_minute`(int) `end_minute`(int) `title`(str) `kind`(str, `course`/`task`)
`source`(str) `ref_id`(str) `week_no`(int|null)。

`free_slots[]`：`date`(date) `start_minute`(int) `end_minute`(int) `minutes`(int)。

`tasks[]`：`task_id`(str) `name`(str) `type`(`one_time`/`long_term`) `completed`(bool)
`estimated_minutes`(int|null) `estimated_status`(`known`/`unknown`)
`due_date`/`planned_date`/`available_from`(date|null) `due_at`(ISO|null)。

枚举速查：`status` = ok/partial/blocked；`semester.status` = ok/missing；
`workload.status` = known/partial；`freshness.overall` = ok/partial/blocked；
`freshness.task_occurrences` = ok/published/missing/unavailable。

## 三、三条必须知道的规则（适配层最容易踩）

1. **`status = partial` 时 `free_slots` 只保证「没有课」，不保证「没有任务」。**
   长周期任务的实例由客户端发布，服务端不展开。把它当「整段空闲」会排到已经占用的时间上。
2. **单次任务的 `estimated_minutes` 恒为 `null`。** `one_time_reminders` 表结构上没有时长列。
   出现数字一定是数据来源错了——校验器会直接报 FAIL，不是警告。
3. **`null` / `unknown` / `missing` 三态不可互换**：
   - `null`：结构上没有这个值（不计入 `known_minutes`，计入 `unknown_estimate_count`）
   - `unknown`：`estimated_status=unknown`，走未知分支，**不当 0**
   - `missing`：触发 `blocking`，整条快照降级，**不要静默回退**

## 四、什么会变、什么不会变

- **不会变**：字段名、枚举值、嵌套层级。改这些等于破坏既有消费方，要经 M0 拍板。
- **会变（只增）**：新的 `blocking[].code`、新的 `freshness.*` 取值、`fixed_events[].kind` 新值。
  适配层应对未知值**降级处理而不是抛错**——这也是校验器把 `kind` 枚举做成 FAIL、把新 code 只做提示的原因。
- 快照里**没有 schema 版本字段**。要判断兼容性请用 `status` + 字段存在性，不要臆造版本号。

## 五、当前状态（别当成生产已验证）

- 这份契约来自本地隔离 PostgreSQL 上的 42 项行为验证 + 128 项 Python 测试，**不是正式库**。
- 正式库执行次数仍为 **0**。真实账号数据（脱敏样例）尚未取得，需要用户令牌。
