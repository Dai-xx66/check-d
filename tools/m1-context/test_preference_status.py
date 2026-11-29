"""偏好生命周期状态（unset / active / cleared）与历史失效时段分组的测试。

对应 M0 2026-11-29 14:14 冻结口径第一项、第三项。
SQL 侧同名场景见 isolated/07_preference_status.sql（S1–S5）。
"""
import unittest

from preference_profile import (
    PreferenceError,
    apply_upsert,
    slots_for_day,
    split_slots,
    validate_profile,
)


class TestPreferenceStatus(unittest.TestCase):
    def test_default_is_active(self):
        """不传 status 时按 active 处理，既有调用方行为不变。"""
        data = validate_profile({"confirm": True})
        self.assertEqual(data["preference_status"], "active")

    def test_cleared_wipes_content(self):
        """cleared 必须真清空内容，否则读取方按内容判断会把 cleared 当 active。"""
        data = validate_profile({
            "confirm": True,
            "status": "cleared",
            "preferred_slots": [{"weekday": 4, "start_minute": 710, "end_minute": 800}],
            "focus_minutes": 25,
            "break_minutes": 5,
        })
        self.assertEqual(data["preference_status"], "cleared")
        self.assertEqual(data["preferred_slots"], [])
        self.assertIsNone(data["focus_minutes"])
        self.assertIsNone(data["break_minutes"])

    def test_unset_rejected(self):
        """unset 的语义是「没有这一行」，不是可写的值。"""
        with self.assertRaises(PreferenceError) as ctx:
            validate_profile({"confirm": True, "status": "unset"})
        self.assertEqual(ctx.exception.code, "INVALID_STATUS")

    def test_unknown_status_rejected(self):
        for bad in ("ACTIVE", "deleted", "1", True):
            with self.subTest(status=bad):
                with self.assertRaises(PreferenceError) as ctx:
                    validate_profile({"confirm": True, "status": bad})
                self.assertEqual(ctx.exception.code, "INVALID_STATUS")

    def test_write_result_and_lifecycle_are_separate_fields(self):
        """两个 status 不是一回事：写入结果 ok/unconfirmed，生命周期 active/cleared。"""
        out = apply_upsert(None, {"confirm": True})
        self.assertEqual(out["status"], "ok")
        self.assertEqual(out["preference_status"], "active")

        cleared = apply_upsert(out, {"confirm": True, "status": "cleared"}, expected_version=1)
        self.assertEqual(cleared["status"], "ok")
        self.assertEqual(cleared["preference_status"], "cleared")
        self.assertEqual(cleared["data_version"], 2, "清空也是一次写入，版本必须递增")

    def test_inferred_write_keeps_unconfirmed(self):
        out = apply_upsert(None, {"confirm": True, "source": "inferred"})
        self.assertEqual(out["status"], "unconfirmed")
        self.assertIsNone(out["confirmed_at"])

    def test_cleared_has_no_effective_slots(self):
        data = validate_profile({"confirm": True, "status": "cleared"})
        for weekday in range(1, 8):
            self.assertEqual(slots_for_day(data["preferred_slots"], weekday), [])


class TestSplitSlots(unittest.TestCase):
    """历史超范围时段：原样保留、标记无效、不纳入统计。"""

    def test_splits_valid_and_invalid(self):
        raw = [
            {"weekday": 4, "start_minute": 710, "end_minute": 800},   # 合法
            {"weekday": 9, "start_minute": 100, "end_minute": 200},   # weekday 越界
            {"weekday": 2, "start_minute": 900, "end_minute": 900},   # 零长度
        ]
        usable, invalid = split_slots(raw)
        self.assertEqual(len(usable), 1)
        self.assertEqual(len(invalid), 2)
        self.assertEqual(usable[0]["weekday"], 4)

    def test_invalid_entries_are_preserved_verbatim(self):
        """不删不改：丢数据比留脏数据更难查。"""
        raw = [{"weekday": 9, "start_minute": 100, "end_minute": 200}]
        _, invalid = split_slots(raw)
        self.assertEqual(invalid, raw)

    def test_input_not_mutated(self):
        raw = [{"weekday": 4, "start_minute": 710, "end_minute": 800}]
        snapshot = [dict(x) for x in raw]
        split_slots(raw)
        self.assertEqual(raw, snapshot)

    def test_empty(self):
        self.assertEqual(split_slots([]), ([], []))

    def test_non_object_entry_is_invalid(self):
        usable, invalid = split_slots([[1, 2], "x", None])
        self.assertEqual(usable, [])
        self.assertEqual(len(invalid), 3)


if __name__ == "__main__":
    unittest.main()
