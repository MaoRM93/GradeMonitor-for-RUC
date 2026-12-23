"""运行 python -m unittest scripts.test_curriculum_credits。"""
from tempfile import TemporaryDirectory
from pathlib import Path
from unittest import TestCase
from unittest.mock import Mock, patch

from scripts import build_curriculum_plan as plan


class CreditTests(TestCase):
    def test_general_does_not_balance_largest_or_empty_item(self):
        page = Mock()
        page.extract_text.return_value = "课程修读要求 最低学分要求"
        page.extract_tables.return_value = [[
            ["课程模块", "", "课程修读要求", "最低学分要求", ""],
            ["专业模块", "专业核心课", "必修", "20", "32"],
            ["", "专业选修课", "选修", "8", ""],
            ["", "部类共同课", "必修", "0", ""],
        ]]
        module, = plan.collect_modules(Mock(pages=[page]), 0, 1)
        self.assertEqual(module["credits"], 32)
        self.assertEqual([i["credits"] for i in module["items"]], [20, 8, 0])

    def test_top_does_not_raise_range_to_fill_gap(self):
        table = Mock()
        table.extract.return_value = [
            ["课程模块", "", "课程修读要求", "最低学分要求", ""],
            ["专业模块", "专业核心课", "必修", "20", "30"],
            ["", "专业选修课", "选修", "8-10", ""],
        ]
        page = Mock()
        page.find_tables.return_value = [table]
        module, = plan.collect_top_modules([page], 0, 1, "2026")
        self.assertEqual(module["credits"], 30)
        self.assertEqual([i["credits"] for i in module["items"]], [20, 8])

    def test_section_heading_handles_numbered_and_suffixed_titles(self):
        self.assertEqual(plan._match_section_heading("公共外语课"), "公共外语课")
        self.assertEqual(plan._match_section_heading("公共外语1（非英语专业）"), "公共外语课")
        self.assertEqual(plan._match_section_heading("人工智能与数据技术平台课"), "人工智能与数据技术平台课")
        self.assertEqual(plan._match_section_heading("心理健康教育"), "心理健康教育")
        self.assertEqual(plan._match_section_heading("职业生涯教育"), "职业生涯教育")
        self.assertEqual(plan._match_section_heading("美育课程"), "美育课程")

    def test_review_blocks_overwrite_for_surplus_and_shortfall(self):
        for total in [8, 12]:
            module = dict(name="专业模块", credits=total, items=[dict(name="专业核心课", credits=10)])
            major = dict(name="测试", modules=[module])
            data = {"years": {"2026": {"majors": [major]}}}
            with TemporaryDirectory() as tmp, patch.object(plan, "ROOT", Path(tmp)), \
                    patch.object(plan, "OUT", Path(tmp) / "plan.json"), \
                    patch.object(plan, "build", return_value=data):
                plan.OUT.write_text("original")
                with self.assertRaises(SystemExit):
                    plan.main()
                self.assertEqual(plan.OUT.read_text(), "original")
                self.assertEqual(module["items"][0]["credits"], 10)
