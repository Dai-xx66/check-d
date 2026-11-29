"""单次 / 周期任务的完成态语义测试。

背景（2026-11-29 M0 最终验收要求点名）：
修复前的实现只认 `task_completions`，导致**单次任务在 App 里勾了完成、
快照仍当未完成**（负荷虚高）。现在的口径：

  · 单次任务（one_time）  → 读 `one_time_reminders.completed_at`
  · 周期任务（long_term） → 读 `task_completions` 里**窗口内 is_success** 的那条
  · 计时记录（timer_sessions）**不参与**判定：跑过计时器不等于做完了

本文件覆盖 M0 点名的四类：未完成→完成→撤销、仅计时不等于完成、周期任务按对应
完成事实读、负荷计数回归。

跑法：python -m unittest test_completion_semantics -v
"""

import copy
import json
import os
import unittest

from context_snapshot import build_snapshot

HERE = os.path.dirname(os.path.abspath(__file__))
WINDOW = ("2026-11-26", "2026-11-28")


def load_seed() -> dict:
    with open(os.path.join(HERE, "fixtures", "seed.json"), encoding="utf-8") as fh:
        return json.load(fh)


def snap(seed=None, window=WINDOW):
    seed = load_seed() if seed is None else seed
    return build_snapshot(
        window_from=window[0], window_through=window[1],
        semesters=seed.get("semesters", []),
        courses=seed.get("courses", []),
        rules=seed.get("course_schedule_rules", []),
        tasks=seed.get("tasks", []),
        one_time_reminders=seed.get("one_time_reminders", []),
        long_term_tasks=seed.get("long_term_tasks", []),
        completions=seed.get("task_completions", []),
        task_schedules=seed.get("task_schedules", []),
        occurrences_available=seed.get("occurrences_available", False),
        occurrences_cover_window=seed.get("occurrences_cover_window", False),
    )


def task_of(out, tid):
    return next(t for t in out["tasks"] if t["task_id"] == tid)


def set_reminder(seed, tid, **fields):
    for r in seed["one_time_reminders"]:
        if r["task_id"] == tid:
            r.update(fields)
            return seed
    raise AssertionError(f"fixture 里没有 {tid} 的提醒行")


class TestOneTimeCompletion(unittest.TestCase):
    """单次任务：完成事实只看 one_time_reminders.completed_at。"""

    def test_not_completed_then_completed_then_revoked(self):
        """未完成 → 完成 → 撤销，三态都要正确翻转。"""
        # ① 未完成
        seed = copy.deepcopy(load_seed())
        set_reminder(seed, "t-lab-report", completed_at=None)
        out = snap(seed)
        self.assertFalse(task_of(out, "t-lab-report")["completed"])
        open_before = out["workload"]["open_task_count"]

        # ② 完成
        set_reminder(seed, "t-lab-report", completed_at="2026-11-26T10:00:00Z")
        out = snap(seed)
        self.assertTrue(task_of(out, "t-lab-report")["completed"])
        self.assertEqual(out["workload"]["open_task_count"], open_before - 1,
                         "完成后未完成数应 -1")

        # ③ 撤销（清空 completed_at）
        set_reminder(seed, "t-lab-report", completed_at=None)
        out = snap(seed)
        self.assertFalse(task_of(out, "t-lab-report")["completed"],
                         "撤销后必须回到未完成")
        self.assertEqual(out["workload"]["open_task_count"], open_before,
                         "撤销后未完成数应复原")

    def test_task_completion_row_alone_does_not_complete_one_time(self):
        """单次任务即使有 task_completions 行，只要 completed_at 为空就不算完成。

        这条是修复前后的核心差异：旧实现只认 task_completions，
        于是 App 里勾掉完成（写 completed_at）快照却看不到。
        """
        seed = copy.deepcopy(load_seed())
        set_reminder(seed, "t-lab-report", completed_at=None)
        seed["task_completions"] = [
            {"task_id": "t-lab-report", "is_success": True,
             "local_date": "2026-11-26", "timezone": "Asia/Shanghai", "deleted_at": None}
        ]
        out = snap(seed)
        self.assertFalse(task_of(out, "t-lab-report")["completed"],
                         "单次任务的完成事实不能由 task_completions 决定")

    def test_timer_sessions_alone_do_not_complete(self):
        """仅计时 ≠ 完成：塞了计时记录，completed 仍为 False，负荷不减少。

        build_snapshot 根本不读 timer_sessions —— 这是刻意的：跑过计时器
        只说明用户开过表，不说明这件事做完了。把计时当完成会让负荷凭空减少。
        """
        seed = copy.deepcopy(load_seed())
        set_reminder(seed, "t-lab-report", completed_at=None)
        seed["timer_sessions"] = [
            {"task_id": "t-lab-report", "started_at": "2026-11-26T09:00:00Z",
             "duration_seconds": 1500, "state": "finished", "deleted_at": None}
        ]
        out = snap(seed)
        self.assertFalse(task_of(out, "t-lab-report")["completed"])
        self.assertEqual(out["workload"]["known_minutes"], 60,
                         "计时记录不得让负荷减少")


class TestLongTermCompletion(unittest.TestCase):
    """周期任务：只看窗口内 is_success 的完成记录。"""

    def _seed_with_completion(self, **fields):
        seed = copy.deepcopy(load_seed())
        row = {"task_id": "t-vocab", "is_success": True,
               "local_date": "2026-11-26", "timezone": "Asia/Shanghai",
               "deleted_at": None}
        row.update(fields)
        seed["task_completions"] = [row]
        return seed

    def test_success_inside_window_completes(self):
        out = snap(self._seed_with_completion())
        self.assertTrue(task_of(out, "t-vocab")["completed"])
        self.assertEqual(out["workload"]["known_minutes"], 0,
                         "周期任务完成后不再计入已知负荷")

    def test_unsuccessful_row_does_not_complete(self):
        out = snap(self._seed_with_completion(is_success=False))
        self.assertFalse(task_of(out, "t-vocab")["completed"])

    def test_deleted_row_does_not_complete(self):
        out = snap(self._seed_with_completion(deleted_at="2026-11-27T00:00:00Z"))
        self.assertFalse(task_of(out, "t-vocab")["completed"])

    def test_completion_outside_window_does_not_complete(self):
        """窗口外的完成记录不代表这个窗口做过了。"""
        out = snap(self._seed_with_completion(local_date="2026-11-20"))
        self.assertFalse(task_of(out, "t-vocab")["completed"])
        self.assertEqual(out["workload"]["known_minutes"], 60)

    def test_revoked_completion_restores_workload(self):
        """撤销（删掉完成记录）后负荷要回来。"""
        seed = self._seed_with_completion()
        self.assertEqual(snap(seed)["workload"]["known_minutes"], 0)
        seed["task_completions"] = []
        out = snap(seed)
        self.assertEqual(out["workload"]["known_minutes"], 60)
        self.assertFalse(task_of(out, "t-vocab")["completed"])


class TestWorkloadRegression(unittest.TestCase):
    """负荷计数回归：完成与否必须体现在三个计数上，且三态互不串台。"""

    def test_baseline_counts(self):
        out = snap()
        wl = out["workload"]
        # 基线：单次实验报告未完成(unknown) + 周期背单词未完成(known 60)
        self.assertEqual(wl["known_minutes"], 60)
        self.assertEqual(wl["unknown_estimate_count"], 1)
        self.assertEqual(wl["open_task_count"], 2)

    def test_completing_one_time_reduces_unknown_not_known(self):
        """完成一个「时长未知」的任务，应该只减 unknown 和 open，不动 known。"""
        seed = copy.deepcopy(load_seed())
        set_reminder(seed, "t-lab-report", completed_at="2026-11-26T10:00:00Z")
        wl = snap(seed)["workload"]
        self.assertEqual(wl["known_minutes"], 60, "known 不应变化")
        self.assertEqual(wl["unknown_estimate_count"], 0, "unknown 应 -1")
        self.assertEqual(wl["open_task_count"], 1)

    def test_completing_long_term_reduces_known(self):
        seed = copy.deepcopy(load_seed())
        seed["task_completions"] = [
            {"task_id": "t-vocab", "is_success": True, "local_date": "2026-11-27",
             "timezone": "Asia/Shanghai", "deleted_at": None}
        ]
        wl = snap(seed)["workload"]
        self.assertEqual(wl["known_minutes"], 0, "known 应 -60")
        self.assertEqual(wl["unknown_estimate_count"], 1, "unknown 不应变化")
        self.assertEqual(wl["open_task_count"], 1)


if __name__ == "__main__":
    unittest.main()
