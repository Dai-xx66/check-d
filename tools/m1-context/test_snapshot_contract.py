"""ContextSnapshot 运行时兼容性校验器自身的测试。

重点不是「样例能过」，而是**校验器能抓到坏事**——一个只会输出 PASS 的校验器等于没有。
所以下面每条都是「改坏一处 → 必须报错」。
"""
import copy
import json
import unittest

from validate_snapshot import validate

SAMPLE = json.loads((__import__("pathlib").Path(__file__).parent /
                     "samples" / "context_snapshot_sample.json").read_text(encoding="utf-8"))


def run(snap):
    return validate(snap)


class TestBaselineAccepts(unittest.TestCase):
    def test_repo_sample_passes(self):
        rep = run(copy.deepcopy(SAMPLE))
        self.assertEqual(rep.fails, [], f"样例不该有 FAIL：{rep.fails}")

    def test_partial_status_warns_about_free_slots(self):
        rep = run(copy.deepcopy(SAMPLE))
        self.assertTrue(any("free_slots" in w for w in rep.warns),
                        "partial 时必须提醒 free_slots 不保证没有任务")


class TestCatchesBreakage(unittest.TestCase):
    def assertFails(self, snap, keyword):
        rep = run(snap)
        joined = " | ".join(rep.fails)
        self.assertTrue(rep.fails, "应当报错但没有")
        self.assertIn(keyword, joined, f"错误信息里应提到 {keyword}，实际：{joined}")

    def test_missing_top_level_field(self):
        s = copy.deepcopy(SAMPLE); del s["workload"]
        self.assertFails(s, "workload")

    def test_wrong_type_for_minutes(self):
        s = copy.deepcopy(SAMPLE); s["workload"]["known_minutes"] = "30"
        self.assertFails(s, "类型应为 int")

    def test_bad_enum_status(self):
        s = copy.deepcopy(SAMPLE); s["status"] = "done"
        self.assertFails(s, "枚举越界")

    def test_bad_enum_task_type(self):
        s = copy.deepcopy(SAMPLE); s["tasks"][0]["type"] = "recurring"
        self.assertFails(s, "枚举越界")

    def test_one_time_task_must_not_have_estimate(self):
        """单次任务结构上没有时长列；出现数字说明数据来源错了，必须拦。"""
        s = copy.deepcopy(SAMPLE)
        one_time = next(t for t in s["tasks"] if t["type"] == "one_time")
        one_time["estimated_minutes"] = 30
        self.assertFails(s, "单次任务")

    def test_bad_date_format(self):
        s = copy.deepcopy(SAMPLE); s["window"]["from"] = "11/26/2026"
        self.assertFails(s, "类型应为 date")

    def test_bad_iso_format(self):
        s = copy.deepcopy(SAMPLE); s["as_of"] = "2026-11-26 02:35:36"
        self.assertFails(s, "类型应为 iso")

    def test_non_list_array_field(self):
        s = copy.deepcopy(SAMPLE); s["free_slots"] = {"oops": True}
        self.assertFails(s, "类型应为 list")

    def test_element_not_object(self):
        s = copy.deepcopy(SAMPLE); s["blocking"] = ["just a string"]
        self.assertFails(s, "元素应为对象")

    def test_top_level_not_object(self):
        self.assertFails([], "顶层应为对象")

    def test_nullable_field_accepts_null(self):
        s = copy.deepcopy(SAMPLE); s["energy_self_report"] = None
        rep = run(s)
        self.assertEqual(rep.fails, [], "energy_self_report 允许为 null，不该报错")


if __name__ == "__main__":
    unittest.main()
