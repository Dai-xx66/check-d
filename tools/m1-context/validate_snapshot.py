#!/usr/bin/env python3
"""ContextSnapshot 运行时兼容性校验器（给 M0 的适配层用）。

用途：M0 的评分模块要消费 checkd_context_snapshot() 的输出。字段名、类型、可空性、
枚举值一旦猜错，报错会出现在很晚的地方（甚至不报错，只是算错）。这个脚本让这件事变成
一条命令：把你手里的快照 JSON 喂进来，逐字段告诉你哪里对不上。

用法：
  python validate_snapshot.py <snapshot.json>
  python validate_snapshot.py samples/context_snapshot_sample.json     # 基线自检
  python validate_snapshot.py --from-cli fixtures/seed.json           # 现场生成再校验

退出码：0 = 全部通过；1 = 有 FAIL（WARN 不影响退出码）。

三层结果：
  FAIL —— 字段缺失 / 类型不符 / 枚举越界，适配层一定会出问题
  WARN —— 值可疑但不违规（如 status=partial 时 free_slots 只保证没有课）
"""
from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent

# 允许的枚举值。来源：context_snapshot.py 的产出分支，改那边就要同步这里。
ENUMS = {
    "status": {"ok", "partial", "blocked"},
    "semester.status": {"ok", "missing"},
    "workload.status": {"known", "partial"},
    "freshness.overall": {"ok", "partial", "blocked"},
    "freshness.semester": {"ok", "missing"},
    "freshness.task_occurrences": {"ok", "published", "missing", "unavailable"},
    "freshness.completions": {"ok", "missing"},
    "tasks[].estimated_status": {"known", "unknown"},
    "tasks[].type": {"one_time", "long_term"},
    "fixed_events[].kind": {"course", "task"},
}

ISO_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")


class Report:
    def __init__(self) -> None:
        self.fails: list[str] = []
        self.warns: list[str] = []

    def fail(self, path: str, msg: str) -> None:
        self.fails.append(f"{path}: {msg}")

    def warn(self, path: str, msg: str) -> None:
        self.warns.append(f"{path}: {msg}")


def _is_int(v: Any) -> bool:
    return isinstance(v, int) and not isinstance(v, bool)


def check_scalar(rep: Report, obj: dict, key: str, path: str, kind: str,
                 nullable: bool = False) -> Any:
    """kind: str / int / bool / date / iso / list / dict"""
    p = f"{path}{key}"
    if key not in obj:
        rep.fail(p, "字段缺失")
        return None
    v = obj[key]
    if v is None:
        if not nullable:
            rep.fail(p, "不允许为 null")
        return v
    ok = {
        "str": lambda x: isinstance(x, str),
        "int": _is_int,
        "bool": lambda x: isinstance(x, bool),
        "date": lambda x: isinstance(x, str) and bool(DATE_RE.match(x)),
        "iso": lambda x: isinstance(x, str) and bool(ISO_RE.match(x)),
        "list": lambda x: isinstance(x, list),
        "dict": lambda x: isinstance(x, dict),
    }[kind](v)
    if not ok:
        rep.fail(p, f"类型应为 {kind}，实际 {type(v).__name__}={v!r}"[:160])
        return v
    # 数组下标归一化：tasks[0].type 与 fixed_events[3].kind 都归到 ENUMS 里的 [] 形式
    lookup = re.sub(r"\[\d+\]", "[]", f"{path}{key}")
    if lookup in ENUMS and v not in ENUMS[lookup]:
        rep.fail(p, f"枚举越界 {v!r}，允许 {sorted(ENUMS[lookup])}")
    return v


def validate(snap: Any) -> Report:
    rep = Report()
    if not isinstance(snap, dict):
        rep.fail("$", f"顶层应为对象，实际 {type(snap).__name__}")
        return rep

    check_scalar(rep, snap, "as_of", "", "iso")
    check_scalar(rep, snap, "timezone", "", "str")
    check_scalar(rep, snap, "status", "", "str")
    check_scalar(rep, snap, "energy_self_report", "", "int", nullable=True)

    win = check_scalar(rep, snap, "window", "", "dict")
    if isinstance(win, dict):
        check_scalar(rep, win, "from", "window.", "date")
        check_scalar(rep, win, "through", "window.", "date")

    sem = check_scalar(rep, snap, "semester", "", "dict")
    if isinstance(sem, dict):
        check_scalar(rep, sem, "status", "semester.", "str")
        check_scalar(rep, sem, "first_week_start_date", "semester.", "date", nullable=True)
        check_scalar(rep, sem, "total_weeks", "semester.", "int", nullable=True)

    dw = check_scalar(rep, snap, "day_window", "", "dict")
    if isinstance(dw, dict):
        check_scalar(rep, dw, "start_minute", "day_window.", "int")
        check_scalar(rep, dw, "end_minute", "day_window.", "int")

    wl = check_scalar(rep, snap, "workload", "", "dict")
    if isinstance(wl, dict):
        check_scalar(rep, wl, "known_minutes", "workload.", "int")
        check_scalar(rep, wl, "unknown_estimate_count", "workload.", "int")
        check_scalar(rep, wl, "open_task_count", "workload.", "int")
        check_scalar(rep, wl, "status", "workload.", "str")

    fr = check_scalar(rep, snap, "freshness", "", "dict")
    if isinstance(fr, dict):
        for k in ("overall", "semester", "task_occurrences", "completions"):
            check_scalar(rep, fr, k, "freshness.", "str")

    # 数组元素
    fe = check_scalar(rep, snap, "fixed_events", "", "list")
    for i, item in enumerate(fe if isinstance(fe, list) else []):
        path = f"fixed_events[{i}]."
        if not isinstance(item, dict):
            rep.fail(f"fixed_events[{i}]", "元素应为对象")
            continue
        check_scalar(rep, item, "date", path, "date")
        check_scalar(rep, item, "start_minute", path, "int")
        check_scalar(rep, item, "end_minute", path, "int")
        check_scalar(rep, item, "title", path, "str")
        check_scalar(rep, item, "kind", path, "str")
        check_scalar(rep, item, "source", path, "str")
        check_scalar(rep, item, "ref_id", path, "str")
        check_scalar(rep, item, "week_no", path, "int", nullable=True)

    fs = check_scalar(rep, snap, "free_slots", "", "list")
    for i, item in enumerate(fs if isinstance(fs, list) else []):
        path = f"free_slots[{i}]."
        if not isinstance(item, dict):
            rep.fail(f"free_slots[{i}]", "元素应为对象")
            continue
        check_scalar(rep, item, "date", path, "date")
        check_scalar(rep, item, "start_minute", path, "int")
        check_scalar(rep, item, "end_minute", path, "int")
        check_scalar(rep, item, "minutes", path, "int")

    ts = check_scalar(rep, snap, "tasks", "", "list")
    for i, item in enumerate(ts if isinstance(ts, list) else []):
        path = f"tasks[{i}]."
        if not isinstance(item, dict):
            rep.fail(f"tasks[{i}]", "元素应为对象")
            continue
        check_scalar(rep, item, "task_id", path, "str")
        check_scalar(rep, item, "name", path, "str")
        check_scalar(rep, item, "type", path, "str")
        check_scalar(rep, item, "completed", path, "bool")
        check_scalar(rep, item, "estimated_minutes", path, "int", nullable=True)
        check_scalar(rep, item, "estimated_status", path, "str")
        for k in ("due_date", "planned_date", "available_from"):
            check_scalar(rep, item, k, path, "date", nullable=True)
        check_scalar(rep, item, "due_at", path, "iso", nullable=True)

    bl = check_scalar(rep, snap, "blocking", "", "list")
    for i, item in enumerate(bl if isinstance(bl, list) else []):
        if not isinstance(item, dict):
            rep.fail(f"blocking[{i}]", "元素应为对象")
            continue
        check_scalar(rep, item, "code", f"blocking[{i}].", "str")
        check_scalar(rep, item, "message", f"blocking[{i}].", "str")

    # 跨字段规则（适配层最容易踩的三条）
    if isinstance(snap.get("status"), str) and snap["status"] == "partial" and isinstance(fs, list):
        rep.warn("status", "partial 时 free_slots 只保证「没有课」，不保证「没有任务」，别当整段空闲")
    for i, item in enumerate(ts if isinstance(ts, list) else []):
        if not isinstance(item, dict):
            continue
        if item.get("type") == "one_time" and item.get("estimated_minutes") is not None:
            rep.fail(f"tasks[{i}].estimated_minutes",
                     "单次任务结构上没有时长列，必须为 null；出现数字说明数据来源不对")
        if item.get("estimated_status") == "unknown" and item.get("estimated_minutes") is not None:
            rep.warn(f"tasks[{i}]", "estimated_status=unknown 却给了值，两者应一致")
    return rep


def load_from_cli(seed: str) -> Any:
    out = subprocess.run(
        [sys.executable, str(HERE / "context_snapshot.py"), seed,
         "--from", "2026-11-26", "--through", "2026-11-28"],
        capture_output=True, text=True, encoding="utf-8",
    )
    if out.returncode != 0:
        sys.exit(f"CLI 生成失败：{out.stderr[:500]}")
    return json.loads(out.stdout)


def main() -> int:
    args = sys.argv[1:]
    if not args:
        print(__doc__)
        return 1
    if args[0] == "--from-cli":
        snap = load_from_cli(args[1] if len(args) > 1 else "fixtures/seed.json")
        src = f"（现场生成自 {args[1]}）"
    else:
        path = Path(args[0])
        if not path.exists():
            sys.exit(f"文件不存在：{path}")
        snap = json.loads(path.read_text(encoding="utf-8"))
        src = f"（{path}）"

    rep = validate(snap)
    for w in rep.warns:
        print(f"WARN  {w}")
    for f in rep.fails:
        print(f"FAIL  {f}")
    print()
    if rep.fails:
        print(f"不兼容：{len(rep.fails)} 项 FAIL，{len(rep.warns)} 项 WARN {src}")
        return 1
    print(f"兼容：0 项 FAIL，{len(rep.warns)} 项 WARN {src}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
