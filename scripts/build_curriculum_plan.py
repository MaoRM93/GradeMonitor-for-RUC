"""把培养方案 PDF 抽取为结构化的修读要求清单（离线构建，不进运行时依赖）。

用法：
    PYTHONPATH=<pdfplumber 所在目录> python3 scripts/build_curriculum_plan.py

输出：assets/curricula/curriculum_plan.json
结构：{"years": {"2025": {"majors": [{"name", "total", "modules": [
          {"name", "credits", "items": [{"name", "credits", "note"}]}]}]}}}
"""
from __future__ import annotations

import csv
import io
import json
import re
import sys
from pathlib import Path

import pdfplumber

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "assets" / "curricula" / "curriculum_plan.json"
ENC_DIR = ROOT / "assets" / "curricula"
PLAN_KEY = b"SnShSAul5176K4h4hufxCrmSs7zUfvbo"
SOURCES = {
    "2024": Path("/Users/admin/Downloads/2024.pdf"),
    "2025": Path("/Users/admin/Downloads/2025.pdf"),
    "2026": Path("/Users/admin/Downloads/2026.pdf"),
}
# 拔尖创新人才培养方案（含双学位/辅修组合项目）单独成册：作为同学年的独立培养方案追加。
TOP_SOURCES = {
    "2024": Path(
        "/Users/admin/Desktop/【2】2024级拔尖创新人才培养方案.pdf"
    ),
    "2025": Path(
        "/Users/admin/Desktop/2 2025拔尖 11校250722.pdf"
    ),
    "2026": Path(
        "/Users/admin/Desktop/2 2026级 拔尖创新人才培养方案.pdf"
    ),
}

GOAL = "（一）培养目标"
STOP_MARKS = ("（五）课程地图", "（五）培养路线图")
GENERIC_LABELS = {
    "必修模块",
    "选修模块",
    "必修",
    "选修",
    "限选",
    "任选",
    "课程模块",
    "模块",
    "部类核心课",
    "基础技能",
    "素质教育",
    "能力训练与拓展",
    "力训练与拓展",
    "通识教育",
    "专业教育",
    "思想政治理论",
    "思想政治",
}
MODULE_NAMES = {
    "通识模块",
    "专业模块",
    "创新训练与科学研究",
    "素质拓展与发展指导",
    "立本模块",
    "卓越模块",
}
NUM_RE = re.compile(r"^\d+(?:\.\d+)?$")
FOOTNOTE_RE = re.compile(r"[〔（(]\s*\d+\s*[〕）)]")
TAIL_DIGIT_RE = re.compile(r"\d+$")
CREDIT_RE = re.compile(r"(\d+(?:\.\d+)?)\s*(?:个)?学分")
JUNK_MAJOR_RE = re.compile(r"^[一二三四五六七八九十]、|修读方案|修读指导计划|培养方案$")
# 课程表行一定以"学分 学期"结尾（如"经济法 2 2""社会科学研究方法 2 E"），
# 回溯专业名时不能把它们当成专业名——中法学院等版面把课程表压到"培养目标"上一行。
COURSE_ROW_RE = re.compile(r"\s\d+(?:\s+\S+)?$")
COURSE_MAP = "一、课程体系"
TABLE_HEADERS = ("课程名称 学分 开课学期", "课程模块 课程名称 学分 开课学期")
# 版心抬头、表头与学院名都不是专业名：中法学院等版面会把它们压在培养目标上方。
LAYOUT_NOISE = {
    "大类培养方案",
    "2024级本科生培养方案",
    "2025级本科生培养方案",
    "2026级本科生培养方案",
    "课程名称 学分 开课学期",
    "课程模块 课程名称 学分 开课学期",
}
# 修读要求正文被误当成子项名时的特征：这些字符只会出现在要求文本里。
BAD_NAME_RE = re.compile(r"[▲《》。；：，、]|完成|学分|所有课程|修读|共计|至少选修|选修\d+门|在.+选修")
NAME_FIX = {
    "专业核心课原典选修二级学科选修": "专业核心课",
    "思想政治理论课1选修模块": "思想政治理论课",
    "通识课课程群": "通识课程群",
    "专业必修课": "专业必修",
    "毕业（设计）": "毕业论文（设计）",
    "政课": "思想政治理论课",
    "基础技能-公共外语": "公共外语课",
    "部类共同课部类基础课": "部类共同课/部类基础课",
    "公共外语2（非英语专业）": "公共外语课",
    "公共外语（非英语专业）": "公共外语课",
    "大学外语（英语专业）": "公共外语课",
    "公共外语2公共数学数据与信息技术平台课": "公共外语/公共数学/数据与信息技术平台课",
    "通识课新生研讨课6美育课程心理健康教育": "通识课/新生研讨课/美育课程/心理健康教育",
}
STATED_TOTAL_RE = re.compile(r"共\s*计?\s*(\d+(?:\.\d+)?)\s*学分")



def clean(cell: str | None) -> str:
    if not cell:
        return ""
    return re.sub(r"\s+", "", str(cell))


def item_name(cell: str) -> str:
    name = FOOTNOTE_RE.sub("", clean(cell))
    name = TAIL_DIGIT_RE.sub("", name)
    return NAME_FIX.get(name, name.strip())


def is_module_label(name: str) -> bool:
    if not name:
        return False
    if name in MODULE_NAMES:
        return True
    return name.endswith("模块") and "课" not in name


def credit_sum(text: str) -> float:
    return round(sum(float(v) for v in CREDIT_RE.findall(text)), 2)


def to_number(value: str) -> float | None:
    if NUM_RE.match(value):
        return float(value)
    m = re.match(r"^(\d+(?:\.\d+)?)\s*[-–~—至]\s*\d+(?:\.\d+)?$", value)
    return float(m.group(1)) if m else None


def layout(row: list[str | None]) -> tuple[int, int, int] | None:
    """从表头行解析 (修读要求起始列, 最低学分列, 模块总学分列)。"""
    values = [clean(c) for c in row]
    req = credit = -1
    for i, v in enumerate(values):
        if "修读要求" in v and req < 0:
            req = i
        if "最低学分" in v and credit < 0:
            credit = i
    if req < 0 or credit < 0:
        return None
    total = credit + 1 if credit + 1 < len(values) else credit
    return req, credit, total


def parse_row(
    row: list[str | None], cols: tuple[int, int, int]
) -> tuple[str, str, float | None, float | None, float | None, float | None]:
    """返回 (子项名, 修读要求, 子项学分, 模块总学分, 要求文本里写明的学分, 要求文本内学分和)。"""
    req_col, credit_col, total_col = cols
    values = [clean(c) for c in row]

    def num_at(index: int) -> float | None:
        return to_number(values[index]) if index < len(values) else None

    def usable(v: str) -> bool:
        if not v or NUM_RE.match(v) or v in GENERIC_LABELS or is_module_label(v):
            return False
        # 修读要求正文不能当子项名：它一定带句读或"学分"字样。
        return not BAD_NAME_RE.search(v)

    # 子项名有时比修读要求正文更长（如"国际性学习课程"对"选修2学分课程"），
    # 不能简单取最长格；优先选不是合法子项名的格子作为要求正文。
    candidates = [
        (i, values[i])
        for i in range(req_col, min(max(credit_col, req_col), len(values)))
        if values[i]
    ]
    req_candidates = [(i, v) for i, v in candidates if not usable(v)]
    req_idx, req_text = max(req_candidates or candidates, key=lambda x: len(x[1]), default=(-1, ""))

    credit = num_at(credit_col)
    module_credit = num_at(total_col) if total_col != credit_col else None

    # 子项名是学分列左侧第一个"像名字"的格子。表格把名字写得比要求长时
    # （"国际性学习课程〔4〕" 对 "选修 2 学分课程"），从左往右扫才不会认错。
    name = ""
    for i in range(0, min(credit_col, len(values))):
        if i == req_idx and i >= req_col:
            continue
        if usable(values[i]):
            name = item_name(values[i])
            break

    stated = STATED_TOTAL_RE.search(req_text)
    stated_value = float(stated.group(1)) if stated else None
    if credit is None:
        credit = stated_value if stated_value is not None else credit_sum(req_text)
    return name, req_text, credit, module_credit, stated_value, credit_sum(req_text)


def course_map_pages(pdf) -> list[tuple[int, str]]:
    """课程体系首页：专业名固定写在"一、课程体系"上一行，是最可靠的专业名来源。"""
    found: list[tuple[int, str]] = []
    for idx, page in enumerate(pdf.pages):
        text = page.extract_text() or ""
        if COURSE_MAP not in text:
            continue
        lines = [ln.strip() for ln in text.split("\n") if ln.strip()]
        pos = next(i for i, ln in enumerate(lines) if COURSE_MAP in ln)
        for back in range(pos - 1, -1, -1):
            candidate = lines[back]
            if candidate in LAYOUT_NOISE:
                continue
            if candidate.endswith("学院") or len(candidate) > 24:
                continue
            found.append((idx, candidate))
            break
    return found


def major_pages(pdf) -> list[tuple[int, str]]:
    maps = course_map_pages(pdf)
    pages: list[tuple[int, str]] = []
    for idx, page in enumerate(pdf.pages):
        text = page.extract_text() or ""
        if GOAL not in text:
            continue
        lines = [ln.strip() for ln in text.split("\n") if ln.strip()]
        pos = lines.index(GOAL)
        name = ""
        # 课程表压在本页上方时，回溯只会撞到课程名，直接用最近的课程体系页专业名。
        table_above = any(h in text for h in TABLE_HEADERS)
        for back in range(pos - 1, -1, -1) if not table_above else ():
            candidate = lines[back]
            if JUNK_MAJOR_RE.search(candidate) or len(candidate) > 24:
                continue
            if candidate in LAYOUT_NOISE or candidate.endswith("学院"):
                continue
            if len(candidate) < 2 or "：" in candidate or COURSE_ROW_RE.search(candidate):
                continue
            name = candidate
            break
        if not name:
            # 版面把课程表挤在培养目标上方时，退回到最近一个课程体系页的专业名。
            for map_idx, map_name in reversed(maps):
                if map_idx < idx:
                    name = map_name
                    break
        if not name:
            continue
        if any(old == name for _, old in pages):
            # 中法学院另列同名培养方案，不可与普通专业合并。
            if any("中法学院" in (p.extract_text() or "") for p in pdf.pages[max(0, idx - 8):idx + 1]):
                name += "（中法学院）"
        pages.append((idx, name))
    return pages


def split_combo(name: str) -> list[str]:
    """合并单元格会把多个子项名挤进一格（"部类共同课/部类基础课"）。"""
    parts = [p for p in re.split(r"[/、]", name) if p]
    return parts if len(parts) > 1 else []


def credit_issues(plan):
    """仅报告差异，绝不根据差额修改课程要求。"""
    for year, data in plan["years"].items():
        for major in data["majors"]:
            for module in major["modules"]:
                detail = round(sum(i["credits"] for i in module["items"]), 2)
                if abs(module["credits"] - detail) > 0.01:
                    items = "、".join(f'{i["name"]} {i["credits"]:g}' for i in module["items"])
                    yield year, major["name"], module["name"], module["credits"], detail, items


def collect_modules(pdf, start: int, end: int) -> list[dict]:
    modules: list[dict] = []
    current: dict | None = None
    pending: list[str] = []
    last_name = ""
    for idx in range(start, end):
        page = pdf.pages[idx]
        text = page.extract_text() or ""
        if "修读要求" not in text and not (modules and ("专业" in text or "卓越" in text)):
            continue
        if any(mark in text for mark in STOP_MARKS) and "最低学分要求" not in text:
            continue
        for table in page.extract_tables():
            # 无表头续页沿用标准六列表格，仅接受明确的模块首行。
            cols = None
            if modules and table and len(table[0]) == 6 and clean(table[0][0]) in {"专业模块", "卓越模块"}:
                cols = (2, 4, 5)
            for row in table:
                joined = "".join(clean(c) for c in row)
                if "最低学分" in joined and "修读要求" in joined:
                    cols = layout(row)
                    continue
                if cols is None:
                    continue
                values = [clean(c) for c in row]
                # 普通方案跨列、截字和异名，须在 parse_row 选择子项之前校正。
                if values[0] == "思立本模块" and values[1].startswith("政课"):
                    row = ["立本模块", "思" + values[1], *row[2:]]
                elif values[0] == "素质拓展与发展指":
                    row = ["素质拓展与发展指导", *row[1:]]
                elif values[0] == "创新研究与科研训练":
                    row = ["创新训练与科学研究", *row[1:]]
                head = clean(row[0])
                if head == "立本模块" and "专业核心课" in values and current and current["name"] == head:
                    head = "专业模块"
                if is_module_label(head):
                    current = next((m for m in modules if m["name"] == head), None)
                    if current is None:
                        current = {"name": head, "credits": 0.0, "items": []}
                        modules.append(current)
                    pending = []
                if current is None:
                    continue
                name, req_text, credit, module_credit, stated, _ = parse_row(row, cols)
                # 模块总学分只认模块首行：跨页续页会把分组小计重复写进来（如 39 之后又出现 37）。
                if module_credit and (not current["items"] or not current["credits"]):
                    current["credits"] = max(current["credits"], module_credit)
                merged_name_cell = values[1] if len(values) > 1 else ""
                if (
                    current["name"] == "通识模块"
                    and all(k in merged_name_cell for k in ("思想政治理论课", "公共外语", "公共数学", "公共体育", "通识课程群"))
                ):
                    # 整块子项名被压进一个单元格（管理科学商业数据分析方向），按表内顺序补回。
                    name = "思想政治理论课"
                    pending = ["公共外语", "公共数学", "数据与信息技术平台课", "公共体育", "通识课程群", "国际暑期学校全英文课"]
                if not name and "部类核心课" in values and "部类基础课" in req_text:
                    name = "部类基础课"
                if not name and credit and last_name in ("思想政治理论课", "思政课") and "选修" in req_text:
                    # 思政选修行并入思政子项，不占用合并单元格队列。
                    holder = next((it for it in current["items"] if it["name"] == last_name), None)
                    if holder is not None:
                        holder["credits"] = round(holder["credits"] + (stated or credit), 2)
                    continue
                if not name and pending and credit:
                    name = pending.pop(0)
                elif not name and credit and last_name:
                    # 表格把同一子项的补充要求写成无名行（通识课程群里的新生研讨课、
                    # 心理健康教育），学分要累加回上一个子项，不能丢。
                    holder = next((it for it in current["items"] if it["name"] == last_name), None)
                    if holder is not None:
                        holder["credits"] = round(holder["credits"] + (stated or credit), 2)
                    continue
                if (
                    not name
                    or "学分" in name
                    or "课程模块" in name
                    or BAD_NAME_RE.search(name)
                ):
                    continue
                combo = split_combo(name)
                if combo:
                    name, pending = combo[0], combo[1:]
                elif len(name) > 18:
                    continue
                if pending and name in pending:
                    pending.remove(name)
                last_name = name
                existing = next((it for it in current["items"] if it["name"] == name), None)
                raw_credit = to_number(values[cols[1]]) if cols[1] < len(values) else None
                if current["name"] == "立本模块" and name in ("思想政治理论课", "思政课") and stated is not None:
                    value = stated
                else:
                    value = raw_credit if raw_credit is not None else (stated if stated is not None else (credit or 0.0))
                if existing is None:
                    current["items"].append(
                        {
                            "name": name,
                            "credits": round(value, 2),
                            "note": req_text[:200],
                            "column": raw_credit,
                        }
                    )
                else:
                    if credit or stated:
                        existing["credits"] = round(max(existing["credits"], value), 2)
    for module in modules:
        # 分项说明中的第一个“共 X 学分”不一定是整行学分。
        column = [it.pop("column") for it in module["items"]]
        if (module["name"] == "专业模块" and all(column)
                and sum(column) == module["credits"]):
            for it, credits in zip(module["items"], column):
                it["credits"] = credits
        # 合并单元格会把“部类共同课 + 部类基础课”的合计写在共同课行，基础课行学分列为空。
        if module["name"] == "专业模块":
            items = module["items"]
            for i in range(len(items) - 1):
                if (
                    items[i]["name"] == "部类共同课"
                    and items[i + 1]["name"] == "部类基础课"
                    and column[i] is not None
                    and column[i + 1] is None
                ):
                    merged = column[i]
                    base = items[i + 1]["credits"]
                    if 0 < base < merged and abs(items[i]["credits"] - merged) < 0.01:
                        items[i]["credits"] = round(merged - base, 2)
        if not module["credits"]:
            module["credits"] = round(sum(it["credits"] for it in module["items"]), 2)
    return [m for m in modules if m["items"]]


def split_economics(modules, year):
    """数字经济两个学院共用一张表，按表内两套最低学分分别展开。"""
    from copy import deepcopy

    for applied in (False, True):
        rows = deepcopy(modules)
        for module in rows:
            for item in module["items"]:
                name = item["name"]
                if name in ("科学与人文素养课", "通识课程群"):
                    item["credits"] = (9 if year == "2024" else 4) + 2 * applied
                elif name == "专业实习":
                    item["credits"] = 0 if applied else 4
                elif name == "公共外语课" and year == "2025":
                    item["credits"] = 2
                elif name == "部类共同课":
                    item["credits"] = (31 + applied) if year == "2026" else 33
                elif name in ("个性化选修课", "专业选修课"):
                    item["credits"] = 18 + ({"2024": 2, "2025": 0, "2026": -2}[year] * applied)
            module["credits"] = sum(item["credits"] for item in module["items"])
        yield ("数字经济（应用经济学院）" if applied else "数字经济"), rows

def split_common(year, key, modules):
    """按年度课程体系拆开跨行的部类核心课小计。"""
    # 2024 商学院“全英文课程”是在部类核心课必修中至少选修 3 学分的子要求，不重复计入模块学分。
    if year == "2024":
        for module in modules:
            if module["name"] == "专业模块":
                for item in module["items"]:
                    if item["name"] == "全英文课程" and "部类核心课" in item.get("note", ""):
                        item["credits"] = 0.0
    # 经回查 PDF 原始表格确认的排版/脚注粘连/错印修正（禁止 blind 配平）。
    module_fixes = {
        ("2024", "统计学", "创新训练与科学研究"): 10.0,  # 汇总表为 10，明细表错印为 100
        ("2024", "外交学", "通识模块"): 51.0,  # 明细合计 19+2+6+3+4+4+11+2=51，原表误印 49
        ("2024", "城市管理", "通识模块"): 60.0,  # 明细合计 60；总学分 151=60+71+10+10，模块列误印 59
        ("2025", "行政管理", "专业模块"): 69.0,  # 原表明细 12+8+25+24=69，小计列误印 71
        ("2025", "信息安全", "专业模块"): 89.0,  # 原表明细 22+4+45+18=89，小计列误印 90
        ("2025", "视觉传达设计", "专业模块"): 72.0,  # 原表明细 28+22+22=72，小计列误印 60
        ("2025", "大数据管理与应用", "立本模块"): 60.0,  # 明细 60；总学分 135=60+59+16，模块列误印 58
        ("2026", "马克思主义理论", "立本模块"): 38.0,  # 培养要求写明立本 38，明细合计 38，模块列误印 34
        ("2026", "应用心理学", "立本模块"): 52.0,  # 原表明细 52，模块列误印 55（总学分 133 同步多算 3）
        ("2026", "日语", "立本模块"): 44.0,  # 明细 44；总学分 164=44+104+16，模块列误印 47
        ("2026", "数学与应用数学（中法学院）", "立本模块"): 81.0,  # 思政课按 12+2=14，明细合计 81；模块列沿用 2025 的 88
        ("2026", "国民经济管理（统计与数据治理方向）", "立本模块"): 91.0,
        ("2026", "传播学（中法学院）", "立本模块"): 84.0,
        ("2026", "法语（中法学院）", "立本模块"): 44.0,
        ("2026", "金融学（中法学院）", "立本模块"): 93.0,
        ("2026", "人力资源管理（中法学院）", "立本模块"): 93.0,
        ("2026", "人工智能（智慧治理方向）", "卓越模块"): 16.0,  # 原表明细 2+6+4+4=16，模块列误印 18
    }
    item_fixes = {
        ("2024", "伦理学", "专业模块", "部类基础课"): 10.0,  # 脚注 1 与 10 粘连成 110
        # 2024 伦理学表格把专业核心课与专业选修课合并为 39 学分（26 必修 + 13 选修），
        # 正文要求分别为 26/13；拆分后模块 71 与总学分 129 仍闭合。
        ("2024", "伦理学", "专业模块", "专业核心课"): 26.0,
        ("2024", "伦理学", "专业模块", "专业选修课"): 13.0,
        ("2024", "农林经济管理", "通识模块", "思想政治理论课"): 19.0,  # 选修 2 学分由三农课程抵扣
        ("2024", "农村区域发展", "通识模块", "思想政治理论课"): 19.0,
        # 2025/2026 部类核心课合并单元格拆回部类基础课（原表合计数 = 共同课 + 基础课）
        ("2025", "马克思主义理论", "专业模块", "部类基础课"): 11.0,  # 8+11=19; 19+41+16=76
        ("2025", "城市管理", "专业模块", "部类基础课"): 10.0,  # 12+10=22; 22+23+26=71
        ("2025", "数学与应用数学", "专业模块", "部类基础课"): 4.0,  # 4+4=8; 8+55+9=72
        ("2025", "数据计算及应用", "专业模块", "部类基础课"): 4.0,  # 4+4=8; 8+54+9=71
        ("2025", "土地资源管理", "专业模块", "专业选修课"): 25.0,  # 原表 19+6=25; 22+24+25=71
        ("2026", "马克思主义理论", "专业模块", "部类基础课"): 13.0,  # 6+13=19; 19+41+16=76
        ("2026", "城市管理", "专业模块", "部类基础课"): 12.0,  # 12+12=24; 24+23+26=73
        ("2026", "数学与应用数学", "专业模块", "部类基础课"): 4.0,  # 4+4=8; 8+55+9=72
        ("2026", "数据计算及应用", "专业模块", "部类基础课"): 4.0,  # 4+4=8; 8+57+9=74
        ("2026", "土地资源管理", "专业模块", "专业选修课"): 25.0,  # 原表 19+6=25; 24+24+25=73
        ("2024", "信息资源管理", "专业模块", "部类基础课"): 14.0,  # 必修 12 + 任选 2（正文写明 2 学分，表格误作 3）；总学分 139 闭合
        ("2024", "大数据管理与应用", "专业模块", "部类基础课"): 14.0,
        ("2024", "农村区域发展", "通识模块", "通识课程群"): 11.0,  # 正文 6+1+2+2=11，表格学分列误印 10
        ("2025", "国民经济管理", "立本模块", "思想政治理论课"): 21.0,  # 思政单元格为 19+2 两行合并，合计 21；总学分 138 闭合
        ("2025", "法学", "立本模块", "思想政治理论课"): 19.0,  # 选修 2 学分可由专业核心课免修，表列最低 19；总学分 149 闭合
        ("2026", "数据科学与大数据技术", "立本模块", "公共体育"): 4.0,  # 正文 2+2=4，表格误印 2
        ("2026", "视觉传达设计", "立本模块", "人工智能与数据技术平台课"): 2.0,  # 正文"计2学分"，表格误印 4
        ("2026", "环境设计", "立本模块", "科学与人文素养课"): 4.0,  # 正文"选修4学分课程"，表格误印 2
    }
    if year == "2025" and key in {
        "管理科学（商业数据分析方向）",
        "会计学",
        "会计学（智能会计方向）",
        "财务管理",
        "市场营销",
        "贸易经济",
        "贸易经济（国际商务方向）",
    }:
        item_fixes[(year, key, "立本模块", "思想政治理论课")] = 21.0
    for module in modules:
        mk = (year, key, module["name"])
        if mk in module_fixes:
            module["credits"] = module_fixes[mk]
        for item in module["items"]:
            ik = (year, key, module["name"], item["name"])
            if ik in item_fixes:
                item["credits"] = item_fixes[ik]
    if year == "2024" and key == "俄语":
        # 印刷页 430，思政必修 19 + 选修 2，外语最低要求 6。
        for module in modules:
            if module["name"] == "通识模块":
                for item in module["items"]:
                    if item["name"] == "思想政治理论课":
                        item["credits"] = 21.0
                    elif item["name"] == "公共外语课":
                        item["credits"] = 6.0
    if year not in ("2025", "2026"):
        return
    module = next((m for m in modules if m["name"] == "专业模块"), None)
    if not module:
        return
    items = {i["name"]: i for i in module["items"]}
    if "部类共同课" not in items:
        return
    recent = year == "2026"
    common = {"马克思主义理论": 6 if recent else 8, "城市管理": 12,
              "数学与应用数学": 4, "数据计算及应用": 4}.get(key)
    # 管理学科共同课 3+2+2+2+3，基础课与共同课共用一格。
    if "计量经济学B" in items.get("部类基础课", {}).get("note", "") and "企业战略管理" in items["部类基础课"]["note"]:
        common = 12
        items["专业选修课"]["credits"] = 10 if recent or key == "会计学（智能会计方向）" else 12
        subtotal = 34 if key == "财务管理" else 28 if key.startswith("贸易经济") else 31
        items["部类基础课"]["credits"] = subtotal - common
    if not recent and key in ("计算机科学与技术", "信息安全"):
        items["部类共同课"]["credits"] = 22
    if common is not None:
        items["部类共同课"]["credits"] = common

SECTION_PATTERNS = [
    (re.compile(r"思想政治理论课|思政课"), "思想政治理论课"),
    (re.compile(r"公共外语|大学外语|基础技能-公共外语"), "公共外语课"),
    (re.compile(r"公共数学"), "公共数学课"),
    (re.compile(r"人工智能与数据技术|数据与信息技术"), "人工智能与数据技术平台课"),
    (re.compile(r"新生引导"), "新生引导课"),
    (re.compile(r"新生研讨"), "新生研讨课"),
    (re.compile(r"科学与人文素养"), "科学与人文素养课"),
    (re.compile(r"公共体育"), "公共体育课"),
    (re.compile(r"美育"), "美育课程"),
    (re.compile(r"劳动教育"), "劳动教育"),
    (re.compile(r"心理健康"), "心理健康教育"),
    (re.compile(r"职业生涯"), "职业生涯教育"),
    (re.compile(r"军事"), "军事课"),
    (re.compile(r"志愿服务"), "志愿服务"),
    (re.compile(r"通识课程群"), "通识课程群"),
    (re.compile(r"通识课"), "通识课"),
    (re.compile(r"国际暑期学校"), "国际暑期学校全英文课"),
    (re.compile(r"部类核心课"), "部类核心课"),
    (re.compile(r"专业基础课"), "专业基础课"),
    (re.compile(r"专业核心课"), "专业核心课"),
    (re.compile(r"专业选修课"), "专业选修课"),
    (re.compile(r"个性化选修课"), "个性化选修课"),
    (re.compile(r"研究训练"), "研究训练"),
    (re.compile(r"专业特色创新训练"), "专业特色创新训练"),
    (re.compile(r"创新引导课"), "创新引导课"),
    (re.compile(r"专业实习"), "专业实习"),
    (re.compile(r"毕业论文"), "毕业论文（设计）"),
    (re.compile(r"国际性学习"), "国际性学习课程"),
    (re.compile(r"其他专业实践|其它专业实践"), "其他专业实践活动"),
    (re.compile(r"公共选修课"), "公共选修课"),
]
CATALOG_HEADING_RE = re.compile(
    r"^(?:[（(][一二三四五六七八九十\d]+[）)]|[一二三四五六七八九十\d]+[,、.])\s*(.+)"
)


def open_plan_pdf(year: str):
    path = SOURCES[year]
    if path.exists():
        return pdfplumber.open(path)
    return open_encrypted_pdf(year)


def open_encrypted_pdf(year: str):
    enc = ENC_DIR / f"{year}.pdf.enc"
    if not enc.exists():
        return None
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM

    raw = enc.read_bytes()
    if raw[:5] != b"GMCP1":
        raise ValueError(f"{enc} 文件头异常")
    pdf_bytes = AESGCM(PLAN_KEY).decrypt(raw[5:17], raw[17:], year.encode())
    return pdfplumber.open(io.BytesIO(pdf_bytes))


def norm_course_title(raw: str) -> str:
    s = re.sub(r"\s+", "", str(raw or "").replace("\u3000", " "))
    s = s.replace("(", "（").replace(")", "）")
    return s.upper()


def _page_lines_with_top(page) -> list[tuple[float, str]]:
    words = page.extract_words() or []
    rows: dict[int, list[dict]] = {}
    for w in words:
        rows.setdefault(round(w["top"] / 4), []).append(w)
    out: list[tuple[float, str]] = []
    for k in sorted(rows):
        ws = sorted(rows[k], key=lambda x: x["x0"])
        out.append((min(w["top"] for w in ws), "".join(w["text"] for w in ws)))
    return out


def _scope_matches_major(scope: str, major_name: str) -> bool:
    if not scope:
        return True
    s = norm_course_title(scope).rstrip("1")
    m = norm_course_title(major_name)
    m_base = re.sub(r"（.*?）", "", m)
    s_base = re.sub(r"（.*?）", "", s)
    if s == m or s_base == m:
        return True
    if "共同课" in s and (s_base.startswith(m_base) or m_base in s):
        return True
    if s.endswith("类"):
        cls = s[:-1]
        if cls in m_base or (cls == "环境" and "环境" in m):
            return True
        if cls == "计算机" and any(k in m for k in ("计算机", "信息", "数据科学", "软件")):
            return True
    if m.startswith(s):
        return True
    return False


def _match_section_heading(text: str) -> str:
    """把课程体系里的小节标题映射成规范子项名。

    标题常带“（非英语专业）”“平台课”“教育”“课程群”等后缀，
    以及已被清掉的序号，不能只做整串 fullmatch。
    """
    s = re.sub(r"（[^）]*）", "", text).strip()
    s = re.sub(r"^\d+[.、]?", "", s).strip()
    s = re.sub(r"\d+$", "", s).strip()
    allowed_suffixes = ("", "课", "课程", "平台课", "课程群", "课群", "教育")
    for pat, canonical in SECTION_PATTERNS:
        m = pat.match(s)
        if m and s[m.end():] in allowed_suffixes:
            return canonical
    for pat, canonical in SECTION_PATTERNS:
        if pat.fullmatch(text) or pat.fullmatch(text.rstrip("课")):
            return canonical
    return ""


def add_catalog_mapping(target: dict, course_norm: str, cat: str) -> None:
    """同一课程在不同小节出现不同类别时保留全部候选，不静默丢弃后者。"""
    if course_norm not in target:
        target[course_norm] = cat
        return
    current = target[course_norm]
    if current == cat:
        return
    if isinstance(current, list):
        if cat not in current:
            current.append(cat)
        return
    target[course_norm] = [current, cat]


def extract_block_catalog(
    pdf, start_page: int, end_page: int
) -> tuple[dict[str, object], list[tuple[str, str, str]]]:
    """提取大类/学院在「一、课程体系」中列出的全部课程及类别归属。

    返回 (shared_courses, scoped_entries)，其中 scoped_entries 为
    [(course_norm, canonical_cat, scope_major), ...]；同一课程有多个合法类别时
    shared_courses 的值为类别列表，由前端解析为多候选而非强行覆盖。
    """
    shared: dict[str, object] = {}
    scoped: list[tuple[str, str, str]] = []
    cur_sec = ""
    prev_hdr: list[str] | None = None

    for pno in range(start_page, end_page):
        page = pdf.pages[pno]
        events: list[tuple[float, str, object]] = []
        for top, txt in _page_lines_with_top(page):
            cleaned = re.sub(r"[〔（(]\d+[〕）)]", "", txt)
            if re.match(
                r"^[（(][一二三四][）)](立本模块|通识模块|专业模块|卓越模块|创新训练与科学研究|素质拓展与发展指导)",
                cleaned,
            ):
                events.append((top, "mod", cleaned))
            elif (
                CATALOG_HEADING_RE.match(cleaned)
                and not re.match(r"^\d+\.\d+", cleaned)
                and len(cleaned) < 40
            ):
                for pat, canonical in SECTION_PATTERNS:
                    if pat.search(cleaned):
                        events.append((top, "sec", canonical))
                        break
                else:
                    canonical = _match_section_heading(cleaned.strip())
                    if canonical:
                        events.append((top, "sec", canonical))
            else:
                stripped = re.sub(r"\d+$", "", cleaned)
                canonical = _match_section_heading(stripped)
                if canonical:
                    events.append((top, "sec", canonical))
        for t in page.find_tables() or []:
            events.append((t.bbox[1], "tab", t.extract()))
        events.sort(key=lambda e: e[0])

        for _, kind, val in events:
            if kind == "mod":
                cur_sec = ""
            elif kind == "sec":
                cur_sec = str(val)
            elif kind == "tab":
                rows = val if isinstance(val, list) else []
                if not rows:
                    continue
                h = [clean(c) for c in rows[0]]
                name_col = next((ci for ci, c in enumerate(h) if "课程名称" in c), None)
                if name_col is None:
                    name_col = next(
                        (ci for ci, c in enumerate(h) if c in ("名称", "课程")),
                        None,
                    )
                data_rows = rows[1:]
                if name_col is None:
                    if (
                        prev_hdr is not None
                        and len(h) == len(prev_hdr)
                        and h[0] not in ("课程模块", "课程分类", "序号")
                        and not h[0].startswith(("注", "说明"))
                    ):
                        h = prev_hdr
                        name_col = next((ci for ci, c in enumerate(h) if "课程名称" in c), None)
                        if name_col is None:
                            name_col = next(
                                (ci for ci, c in enumerate(h) if c in ("名称", "课程")),
                                None,
                            )
                        data_rows = rows
                    else:
                        prev_hdr = None
                        continue
                prev_hdr = h
                major_col = next((ci for ci, c in enumerate(h) if "专业" in c), None)
                last_cols = [""] * len(h)
                for r in data_rows:
                    vals = [clean(r[ci]) if ci < len(r) else "" for ci in range(len(h))]
                    for ci, cell_val in enumerate(vals):
                        if ci < name_col and cell_val:
                            last_cols[ci] = cell_val
                            for j in range(ci + 1, name_col):
                                last_cols[j] = ""
                    cname = vals[name_col]
                    if (
                        not cname
                        or cname in ("课程名称", "/", "总学分", "学分", "课程模块", "最低学分", "合计", "小计")
                        or re.fullmatch(r"\d+(?:\.\d+)?", cname)
                        or ("学分" in cname and len(cname) > 12)
                    ):
                        continue
                    cname = re.sub(r"〔\d+〕$", "", cname)
                    cn = norm_course_title(cname)
                    if not cn:
                        continue
                    cat = cur_sec
                    prefix_vals = last_cols[:name_col]
                    joined_prefix = " ".join(prefix_vals)
                    if cat == "部类核心课":
                        if "部类共同" in joined_prefix:
                            cat = "部类共同课"
                        elif "部类基础" in joined_prefix:
                            cat = "部类基础课"
                        else:
                            # 部类核心课表按左侧模块分列；未标“部类共同”的数学/数据类
                            # 课程即部类基础课（2024 双学位项目常见）。
                            cat = "部类基础课"
                    for pv in prefix_vals:
                        if pv in ("原典选修", "二级学科选修"):
                            cat = pv
                    if not cat:
                        continue
                    scope = last_cols[major_col] if major_col is not None else ""
                    if scope.startswith(("特别说明", "注：")):
                        continue
                    if scope:
                        scoped.append((cn, cat, scope))
                    else:
                        add_catalog_mapping(shared, cn, cat)

    return shared, scoped



# ---------------------------------------------------------------------------
# 拔尖创新人才培养方案（含双学位/组合培养项目）
# ---------------------------------------------------------------------------
TOP_NOISE = {
    "拔尖创新人才培养方案",
    "拔尖人才班",
    "创新人才班",
    "战略人才班",
    "2024级本科生培养方案",
    "2025级本科生培养方案",
    "2026级本科生培养方案",
    "基础学科拔尖人才培养项目",
    "双学士学位跨学科复合型人才培养项目",
    "跨校（国）国际性人才联合培养项目",
    "跨学科主辅修创新型人才培养项目",
}
TOP_TITLE_SUFFIXES = {
    "双学士学位复合型人才培养项目",
    "复合型人才培养项目",
    "学士学位复合型人才培养项目",
}
YEAR_2024_INNOVATION = {
    "研究训练",
    "科研早培实践",
    "其它专业实践活动",
    "其他专业实践活动",
    "专业实习",
    "毕业论文",
    "毕业论文（设计）",
    "学年论文",
    "原典读书笔记",
}
YEAR_2024_QUALITY = {
    "劳动教育",
    "军事课",
    "职业生涯规划",
    "职业生涯教育",
    "志愿服务",
}

TOP_KNOWN_ITEM_NAMES = sorted(
    {
        "思想政治理论课",
        "思想政治理论课1",
        "公共外语",
        "公共外语课",
        "大学外语",
        "公共数学",
        "数据与信息技术平台课",
        "公共体育",
        "通识课程群",
        "通识课",
        "新生研讨课",
        "心理健康教育",
        "美育课程",
        "国际暑期学校全英文课",
        "吴玉章系列讲座",
        "学科基础课",
        "学科基础",
        "部类核心课",
        "部类共同课",
        "部类基础课",
        "专业核心课",
        "个性化选修课",
        "专业选修课",
        "专业基础课",
        "研究训练",
        "科研实践训练",
        "科研早培实践",
        "其它专业实践活动",
        "其他专业实践活动",
        "专业实践活动",
        "专业实习",
        "毕业论文",
        "毕业论文（设计）",
        "学年论文",
        "原典读书笔记",
        "“卓越三农”综合训练",
        "卓越三农综合训练",
        "学术训练",
        "学术训练项目课",
        "前沿概论课",
        "前沿高阶课",
        "国际视野与学术交流",
        "公共选修课",
        "劳动教育",
        "军事课",
        "职业生涯规划",
        "职业生涯教育",
        "志愿服务",
        "本研衔接",
        "本研贯通课",
        "专业特色创新训练",
        "创新引导课",
        "国际性学习课程",
        "中国概况",
        "中国概况课程",
        "汉语类课程",
    },
    key=len,
    reverse=True,
)


def _split_top_known_names(raw: str) -> list[str]:
    """把被 PDF 合并到一个单元格里的多个子项名拆开（“军事课2职业生涯规划3志愿服务”）。"""
    text = clean(raw)
    text = re.sub(r"[〔(（]\d+[)〕）]", "", text)
    text = re.sub(r"\d+", "", text)
    out: list[str] = []
    i = 0
    while i < len(text):
        for name in TOP_KNOWN_ITEM_NAMES:
            if text.startswith(name, i):
                out.append(name)
                i += len(name)
                break
        else:
            i += 1
    if "部类核心课" in out and ("部类共同课" in out or "部类基础课" in out):
        out = [x for x in out if x != "部类核心课"]
    return out


def _normalize_top_item_name(name: str, year: str) -> str:
    if year == "2024":
        name = re.sub(r"^(?:大学外语|公共外语)\d*(?:（[^）]*）)?$", "公共外语", name)
        if name.startswith("际暑期学校全英文课"):
            name = "国" + name
    return name

TOP_GROUP_LABELS = {
    "必修模块",
    "选修模块",
    "必修",
    "选修",
    "限选",
    "任选",
    "课程模块",
    "模块",
    "基础技能",
    "素质教育",
    "能力训练与拓展",
    "力训练与拓展",
    "通识教育",
    "专业教育",
    "思想政治理论",
    "思想政治",
}
PROFESSIONAL_ITEM_NAMES = {"专业基础课", "专业核心课", "专业选修课"}
EXCELLENT_ITEM_NAMES = {
    "研究训练",
    "专业特色创新训练",
    "专业实习",
    "毕业论文",
    "毕业论文（设计）",
    "国际性学习课程",
    "公共选修课",
    "创新引导课",
}
TOP_GOAL_RE = re.compile(r"^[（(][一二三四五六七八九十]+[）)]\s*培养目标$")
TOP_ROUTE_RE = re.compile(r"^[（(][一二三四五六七八九十]+[）)]\s*培养路线图$")
TOP_RANGE_RE = re.compile(r"^(\d+(?:\.\d+)?)\s*[-–—~至]\s*(\d+(?:\.\d+)?)$")


class _PdfView:
    """只有 pages 的轻量视图，供现有抽取函数复用。"""

    def __init__(self, pages):
        self.pages = pages


def _top_visible_pages(pdf):
    return [p.crop((0, 0, p.width, p.height)) for p in pdf.pages]


def _top_lines(page) -> list[str]:
    return [ln.strip() for ln in (page.extract_text() or "").split("\n") if ln.strip()]


def _clean_title_line(raw: str) -> str:
    return re.sub(r"\s+", "", raw)


def _top_section_starts(pages) -> list[tuple[int, str]]:
    """返回每个培养方案课程体系起始页与项目名称。"""
    out: list[tuple[int, str]] = []
    for idx, page in enumerate(pages):
        lines = _top_lines(page)
        if "一、课程体系" not in lines:
            continue
        pos = lines.index("一、课程体系")
        parts: list[str] = []
        for back in range(pos - 1, -1, -1):
            cand = _clean_title_line(lines[back])
            if not cand:
                continue
            if cand in TOP_NOISE or re.fullmatch(r"20\d{2}级本科生培养方案", cand):
                if parts:
                    break
                continue
            if re.fullmatch(r"[\d.]+", cand) or cand.startswith("详见"):
                if parts:
                    break
                continue
            if len(cand) > 40:
                if parts:
                    break
                continue
            if cand in TOP_TITLE_SUFFIXES:
                parts.append(cand)
                continue
            # 首行是标题主体；再向前只允许继续拼接被换行拆开的标题片段
            parts.append(cand)
            if not parts[-1].endswith(("双学士学位", "双学士学位复合型")):
                break
        if parts:
            title = "".join(reversed(parts))
            if title.endswith("培养方案"):
                title = title[: -len("培养方案")]
            title = title.replace("”学士学位复合型人才培养项目", "”双学士学位复合型人才培养项目")
            if len(title) > 2:
                out.append((idx, title))
    return out


def _top_is_goal(line: str) -> bool:
    return bool(TOP_GOAL_RE.match(re.sub(r"\s+", "", line)))


def _top_goal_pages(pages, start: int, end: int) -> list[tuple[int, str]]:
    goals: list[tuple[int, str]] = []
    for idx in range(start, end):
        lines = _top_lines(pages[idx])
        for pos, line in enumerate(lines):
            if not _top_is_goal(line):
                continue
            direction = ""
            for back in range(pos - 1, -1, -1):
                cand = re.sub(r"\s+", "", lines[back])
                if not cand or cand in TOP_NOISE:
                    continue
                if cand in ("二、专业修读方案",) or len(cand) > 22:
                    break
                if not any(k in cand for k in ("培养目标", "培养要求", "课程", "学分", "模块")):
                    direction = cand
                break
            goals.append((idx, direction))
            break
    return goals


def _top_route_stop(pages, start: int, limit: int) -> int:
    for idx in range(start, limit):
        for line in _top_lines(pages[idx]):
            if TOP_ROUTE_RE.match(re.sub(r"\s+", "", line)):
                return idx + 1
    return limit


def _top_module_name(raw: str) -> str:
    s = clean(raw)
    if not s:
        return ""
    if "本研贯通" in s or "贯通培养" in s:
        return "本研贯通培养模块"
    if "创新训练" in s or ("科学研究" in s and "模块" in s):
        return "创新训练与科学研究"
    if "素质拓展" in s or "发展指导" in s:
        return "素质拓展与发展指导"
    if "立本" in s:
        return "立本模块"
    if "卓越" in s:
        return "卓越模块"
    if "专业" in s and "模块" in s:
        return "专业模块"
    if "通识" in s:
        return "通识模块"
    return s if is_module_label(s) else ""


def _top_parse_credit(raw: str) -> tuple[float | None, tuple[float, float] | None]:
    s = clean(raw)
    if not s:
        return None, None
    if NUM_RE.match(s):
        return float(s), None
    m = TOP_RANGE_RE.match(s)
    if m:
        lo, hi = float(m.group(1)), float(m.group(2))
        return lo, (lo, hi)
    m = re.fullmatch(r"(\d+(?:\.\d+)?)\s*/\s*(\d+(?:\.\d+)?)", s)
    if m:
        lo, hi = float(m.group(1)), float(m.group(2))
        return lo, (lo, hi)
    # “英语专业64；非通用语种专业74” 一类按第一个数值（英语方向）取数，
    # 后续方向变体在 split_top_variants 中显式覆盖。
    m = re.search(r"\d+(?:\.\d+)?", s)
    if m:
        return float(m.group(0)), None
    return None, None


def _top_stated_credit(note: str) -> float | None:
    m = STATED_TOTAL_RE.search(note)
    return float(m.group(1)) if m else None


def _top_pick_name(cells: list[str]) -> str:
    for cell in reversed(cells):
        if not cell:
            continue
        nm = item_name(cell)
        if not nm or nm in TOP_GROUP_LABELS:
            continue
        if "学分" in nm or BAD_NAME_RE.search(nm):
            continue
        if nm.endswith("模块") and nm not in ("部类共同课",):
            continue
        return nm
    return ""


def collect_top_modules(pages, start: int, end: int, year: str = "") -> list[dict]:
    """提取拔尖培养方案“课程模块/课程修读要求/最低学分要求”总表。"""
    modules: list[dict] = []
    current: dict | None = None
    name_queue: list[str] = []

    def module_bucket(name: str) -> dict:
        found = next((m for m in modules if m["name"] == name), None)
        if found is None:
            found = {"name": name, "credits": 0.0, "items": []}
            if name == "本研贯通培养模块":
                found["counts_toward_overall"] = False
            modules.append(found)
        return found

    for idx in range(start, end):
        page = pages[idx]
        for table in page.find_tables() or []:
            rows = table.extract()
            if not rows:
                continue
            header = [clean(c) for c in rows[0]]
            req_hdr = next(
                (
                    i
                    for i, c in enumerate(header)
                    if "课程修读要求" in c or "课程内容及修读要求" in c
                ),
                -1,
            )
            credit_col = next((i for i, c in enumerate(header) if "最低学分" in c), -1)
            if req_hdr >= 0 and credit_col < 0 and len(header) >= 4:
                # 2024 个别表格省略“最低学分要求”表头，学分列固定在倒数第二列。
                credit_col = len(header) - 2
            if req_hdr < 0 or credit_col < 0:
                continue
            total_col = credit_col + 1 if credit_col + 1 < len(header) else -1
            for row in rows[1:]:
                vals = [clean(c) for c in row]
                vals += [""] * (max(credit_col + 1, total_col + 1, len(vals)) - len(vals))
                if not any(vals):
                    continue
                module_label = _top_module_name(vals[0])
                if module_label and current is not None and current["name"] == module_label:
                    # 同页续行的模块标签；只在首次遇到该模块时记录模块总学分
                    pass
                # 两层表头下“课程修读要求”文本列固定在最低学分列前一列：
                # 6 列版在 credit_col-1，5 列版与表头同列。
                text_idx = credit_col - 1 if credit_col - req_hdr >= 2 else req_hdr
                if text_idx >= len(vals) or not vals[text_idx]:
                    candidates = [
                        (len(vals[i]), i)
                        for i in range(req_hdr, credit_col)
                        if i < len(vals) and vals[i]
                    ]
                    if not candidates:
                        continue
                    text_idx = max(candidates)[1]
                req_text = vals[text_idx]
                between = vals[1:text_idx] if text_idx > 1 else []

                if module_label:
                    current = module_bucket(module_label)
                    if total_col >= 0 and (module_total := _top_parse_credit(vals[total_col])[0]):
                        if current["credits"] <= 0:
                            current["credits"] = module_total
                if current is None:
                    continue

                credit_val, _ = _top_parse_credit(vals[credit_col])

                # 部类核心课：表列“部类共同课”学分偶尔把另列的部类基础课一并算入
                # （2025/2026 统计与数据科学 27/22 = 数学 23/18 + 基础课 4）。
                # 要求正文各“共 X 学分”之和小于表列值时，取正文之和作为共同课。
                if "部类核心课" in between or "部类共同课" in between:
                    total = credit_val or _top_stated_credit(req_text)
                    if total:
                        parts = [
                            float(x)
                            for x in re.findall(r"共\s*(\d+(?:\.\d+)?)\s*学分", req_text)
                        ]
                        common = round(sum(parts), 2) if parts and 0 < sum(parts) < total else total
                        current["items"].append({
                            "name": "部类共同课",
                            "credits": round(common, 2),
                            "note": req_text[:200],
                        })
                    continue

                combined: list[str] = []
                for cell in between:
                    found = _split_top_known_names(cell)
                    if len(found) >= 2:
                        combined = found
                        break
                raw_name = _top_pick_name(between)
                if combined:
                    name = _normalize_top_item_name(combined[0], year)
                    name_queue = combined[1:]
                elif any(g in between for g in ("必修模块", "选修模块")) and not raw_name:
                    name = ""
                elif raw_name:
                    name = _normalize_top_item_name(raw_name, year)
                    if name_queue and _normalize_top_item_name(name_queue[0], year) == name:
                        name_queue.pop(0)
                elif name_queue:
                    name = _normalize_top_item_name(name_queue.pop(0), year)
                else:
                    name = ""

                if not name:
                    # 同一子项的补充行：如“思政课 / 选修模块 2 学分”没有重复写名字，
                    # 学分并入上一子项，只更新上一子项的要求。
                    if credit_val and current["items"]:
                        last = current["items"][-1]
                        last["credits"] = round(last["credits"] + credit_val, 2)
                        if req_text and req_text not in last["note"]:
                            last["note"] = (last["note"] + req_text)[:200]
                    continue
                if not vals[credit_col] and "研究生阶段" in req_text and name == "学术训练项目课":
                    # 仅计入研究生阶段的衔接课，不占本科毕业学分
                    continue
                if year == "2024":
                    if name in PROFESSIONAL_ITEM_NAMES and current["name"] != "专业模块":
                        current = module_bucket("专业模块")
                    elif name in YEAR_2024_INNOVATION and current["name"] != "创新训练与科学研究":
                        current = module_bucket("创新训练与科学研究")
                    elif name in YEAR_2024_QUALITY and current["name"] != "素质拓展与发展指导":
                        current = module_bucket("素质拓展与发展指导")
                else:
                    if name in PROFESSIONAL_ITEM_NAMES and current["name"] != "专业模块":
                        current = module_bucket("专业模块")
                    elif name in EXCELLENT_ITEM_NAMES and current["name"] != "卓越模块":
                        current = module_bucket("卓越模块")

                merge_tongshi = year == "2024" and current["name"] == "通识模块" and (
                    name == "通识课"
                    or any(
                        re.sub(r"\d+$", "", c) == "通识课程群" for c in between
                    )
                    or (
                        name in ("新生研讨课", "心理健康教育", "美育课程")
                        and any(it["name"] == "通识课程群" for it in current["items"])
                    )
                )
                if merge_tongshi:
                    name = "通识课程群"

                # 原文表格里个别格子与要求文字不一致时，以要求文字为准；
                # 表格已有明确学分时保留表列值（如平台课 2+2 合计 4）。
                if name == "数据与信息技术平台课" and credit_val is None:
                    m_platform = re.search(r"计\s*(\d+(?:\.\d+)?)\s*学分", req_text)
                    if m_platform:
                        credit_val = float(m_platform.group(1))
                if name == "通识课程群" and all(
                    k in req_text
                    for k in ("通识课", "新生研讨课", "心理健康教育", "美育课程")
                ):
                    parts_sum = 0.0
                    for pat in (
                        r"通识课[^。；\n]{0,30}?(\d+(?:\.\d+)?)\s*学分",
                        r"新生研讨课[^。；\n]{0,30}?(\d+(?:\.\d+)?)\s*学分",
                        r"心理健康教育[^。；\n]{0,30}?(\d+(?:\.\d+)?)\s*学分",
                        r"美育课程[^。；\n]{0,30}?(\d+(?:\.\d+)?)\s*学分",
                    ):
                        m_part = re.search(pat, req_text)
                        if m_part:
                            parts_sum += float(m_part.group(1))
                    if parts_sum > 0:
                        credit_val = round(parts_sum, 2)
                # 个别跨校项目把“2”和下一行的“16”粘成“216”，以原文“计X学分”为准。
                if name == "中国概况课程":
                    m_exact = re.search(r"(?:计|共计)\s*(\d+(?:\.\d+)?)\s*学分", req_text)
                    if m_exact:
                        credit_val = float(m_exact.group(1))
                if name == "本研贯通课":
                    m_min = re.search(r"不少于\s*(\d+(?:\.\d+)?)\s*个?学分", req_text)
                    if m_min:
                        credit_val = float(m_min.group(1))
                if credit_val is None:
                    credit_val = _top_stated_credit(req_text)
                if credit_val is None:
                    note_sum = credit_sum(req_text)
                    if note_sum > 0:
                        credit_val = note_sum
                if credit_val is None:
                    existing = next((it for it in current["items"] if it["name"] == name), None)
                    if existing is not None:
                        continue
                    # 纯文字说明行（如“部类基础课”分项说明）没有独立学分，跳过
                    if name in ("部类基础课",):
                        continue
                    credit_val = 0.0

                existing = next((it for it in current["items"] if it["name"] == name), None)
                if existing is not None:
                    if merge_tongshi:
                        existing["credits"] = round(existing["credits"] + credit_val, 2)
                        if req_text and req_text not in existing["note"]:
                            existing["note"] = (existing["note"] + " " + req_text)[:200]
                    elif credit_val and credit_val > existing["credits"]:
                        existing["credits"] = round(credit_val, 2)
                    continue
                item = {
                    "name": name,
                    "credits": round(credit_val, 2),
                    "note": req_text[:200],
                }
                current["items"].append(item)

    # 只在表格缺少模块学分时汇总明细，保留原表差异。
    order = {"立本模块": 0, "通识模块": 1, "专业模块": 2, "创新训练与科学研究": 3, "卓越模块": 3, "素质拓展与发展指导": 4, "本研贯通培养模块": 5}
    modules.sort(key=lambda m: order.get(m["name"], 99))
    clean_modules: list[dict] = []
    for module in modules:
        items = module["items"]
        if not items:
            continue
        detail = round(sum(it["credits"] for it in items), 2)
        raw = round(module["credits"], 2)
        module["credits"] = raw if raw > 0 else detail
        clean_modules.append(module)
    return clean_modules


def _set_top_item_credits(modules: list[dict], changes: dict[str, float]) -> None:
    for module in modules:
        for item in module["items"]:
            if item["name"] in changes:
                item["credits"] = round(changes[item["name"]], 2)
        module["credits"] = round(sum(it["credits"] for it in module["items"]), 2)


def _clone_modules(modules: list[dict]) -> list[dict]:
    import copy

    return copy.deepcopy(modules)


def _split_top_variants(
    year: str, title: str, modules: list[dict], display_name: str
) -> list[tuple[str, list[dict]]]:
    """处理同一项目内按培养方向/第一外语分叉的学分要求。"""
    if "数据计算及应用" in title:
        if year == "2025":
            a, b = {"专业核心课": 46.0, "专业选修课": 16.0}, {"专业核心课": 44.0, "专业选修课": 18.0}
        else:
            a, b = {"专业核心课": 44.0, "专业选修课": 16.0}, {"专业核心课": 43.0, "专业选修课": 17.0}
        m1, m2 = _clone_modules(modules), _clone_modules(modules)
        _set_top_item_credits(m1, a)
        _set_top_item_credits(m2, b)
        base = display_name
        return [
            (f"{base}（智能科学）", m1),
            (f"{base}（数据智能）", m2),
        ]
    if year == "2026" and "涉外法治" in title and "战略" not in title:
        m1, m2 = _clone_modules(modules), _clone_modules(modules)
        _set_top_item_credits(m1, {"公共外语课": 8.0, "专业核心课": 64.0, "专业选修课": 24.0})
        _set_top_item_credits(m2, {"公共外语课": 6.0, "专业核心课": 74.0, "专业选修课": 20.0})
        return [
            (f"{display_name}（英语）", m1),
            (f"{display_name}（非通用语种）", m2),
        ]
    if year == "2024" and "统计—公共管理" in title:
        fixed = []
        for module in modules:
            if module["name"] != "专业模块":
                fixed.append(module)
                continue
            items = []
            for item in module["items"]:
                if item["name"] == "部类共同课":
                    common = _clone_modules([{"name": "", "credits": 0, "items": [item]}])[0]["items"][0]
                    common["credits"] = 20.0
                    items.append(common)
                    items.append(
                        {
                            "name": "部类基础课",
                            "credits": 35.0,
                            "note": "完成【数学类】【数据科学类】模块所有课程。",
                        }
                    )
                else:
                    items.append(item)
            module["items"] = items
            module["credits"] = round(sum(it["credits"] for it in items), 2)
            fixed.append(module)
        return [(display_name, fixed)]
    if year == "2026" and "全球治理" in title:
        m1, m2 = _clone_modules(modules), _clone_modules(modules)
        _set_top_item_credits(m1, {"公共外语课": 8.0, "专业核心课": 72.0, "专业选修课": 24.0})
        _set_top_item_credits(m2, {"公共外语课": 6.0, "专业核心课": 82.0, "专业选修课": 16.0})
        return [
            (f"{display_name}（英语）", m1),
            (f"{display_name}（非通用语种）", m2),
        ]
    return [(display_name, modules)]


def build_top(year: str, path: Path) -> tuple[list[dict], list[dict[str, object]]]:
    """解析拔尖创新人才培养方案 PDF，返回 (专业条目, 课程体系目录列表)。"""
    import pdfplumber

    pdf = pdfplumber.open(path) if path.exists() else open_encrypted_pdf(f"{year}-top")
    if pdf is None:
        raise FileNotFoundError(f"{year} 拔尖培养方案缺失")
    try:
        pages = _top_visible_pages(pdf)
        starts = _top_section_starts(pages)
        proxy = _PdfView(pages)
        catalogs: list[dict[str, object]] = []
        majors: list[dict] = []
        for ci, (cstart, title) in enumerate(starts):
            cend = starts[ci + 1][0] if ci + 1 < len(starts) else len(pages)
            goals = _top_goal_pages(pages, cstart, cend)
            if not goals:
                print(f"  跳过 {year} {title}：未定位到培养目标", file=sys.stderr)
                continue
            first_goal = goals[0][0]
            shared, scoped_entries = extract_block_catalog(proxy, cstart, first_goal)
            cat_idx = len(catalogs)
            catalogs.append(shared)
            multi_direction = len(goals) > 1
            for gi, (gpage, direction) in enumerate(goals):
                gend = goals[gi + 1][0] if gi + 1 < len(goals) else cend
                stop = _top_route_stop(pages, gpage, gend)
                modules = collect_top_modules(pages, gpage, stop, year=year)
                if not modules:
                    print(f"  跳过 {year} {title} 第 {gi + 1} 个方向：未抽到模块", file=sys.stderr)
                    continue
                if multi_direction:
                    display = f"{title}·{direction}" if direction and direction != title else title
                else:
                    display = title
                for variant_name, variant_modules in _split_top_variants(year, title, modules, display):
                    # 拔尖/双学位项目部分表格把项目总学分误读到立本模块，或把卓越模块合计误读为单一子项学分；
                    # 此处仅针对已核对与“原文总学分”完全闭合的项目修正模块小计。
                    top_module_totals = {
                        ("2025", "“涉外法治”创新人才班", "立本模块"): 47.0,
                        ("2025", "涉外法治战略人才班", "立本模块"): 45.0,
                        ("2025", "中意美三学位管理学战略人才班（中国学生）", "立本模块"): 49.0,
                        ("2026", "涉外法治战略人才班", "立本模块"): 38.0,
                        ("2026", "中意美三学位管理学战略人才班（中国学生）", "立本模块"): 42.0,
                        ("2026", "中意美三学位管理学战略人才班（国际学生）", "卓越模块"): 11.0,
                        ("2024", "“政治学—历史学”双学士学位复合型人才培养项目", "素质拓展与发展指导"): 8.0,
                        ("2024", "“大数据技术—农林经济管理”双学士学位复合型人才培养项目", "素质拓展与发展指导"): 10.0,
                        ("2024", "“数据科学-营销管理”双学士学位复合型人才培养项目", "专业模块"): 98.0,
                        ("2024", "中意美三学位管理学本科项目（国际学生）", "创新训练与科学研究"): 4.0,
                    }
                    top_item_fixes = {
                        ("2025", "历史学类拔尖人才班·考古学", "卓越模块", "专业特色创新训练"): 4.0,
                        ("2025", "社会科学基础理论拔尖人才班", "专业模块", "专业选修课"): 16.0,
                        ("2024", "全球治理与国际事务实验班", "专业模块", "个性化选修课"): 28.0,
                        ("2024", "历史学类强基班·世界史专业方向", "通识模块", "数据与信息技术平台课"): 2.0,
                    }
                    if (
                        year == "2024"
                        and variant_name == "“大数据技术—农林经济管理”双学士学位复合型人才培养项目"
                    ):
                        # 表头跨页把“卓越三农”综合训练挤进素质拓展小节，模块合计显示其属创新训练（12=8+4，素质 10）。
                        quality = next((m for m in variant_modules if m["name"] == "素质拓展与发展指导"), None)
                        innovation = next((m for m in variant_modules if m["name"] == "创新训练与科学研究"), None)
                        if quality and innovation:
                            moved = next((it for it in quality["items"] if it["name"] == "“卓越三农”综合训练"), None)
                            if moved:
                                quality["items"].remove(moved)
                                innovation["items"].append(moved)
                    for mod in variant_modules:
                        key = (year, variant_name, mod["name"])
                        if key in top_module_totals:
                            mod["credits"] = top_module_totals[key]
                        for item in mod["items"]:
                            ik = (year, variant_name, mod["name"], item["name"])
                            if ik in top_item_fixes:
                                item["credits"] = round(top_item_fixes[ik], 2)
                    total = round(sum(m["credits"] for m in variant_modules if m.get("counts_toward_overall", True)), 2)
                    stage_text = "\n".join(
                        pages[k].extract_text() or "" for k in range(gpage, stop)
                    )
                    stated = [
                        float(x)
                        for x in re.findall(r"总学分[^\d]{0,10}(\d+(?:\.\d+)?)", stage_text)
                    ]
                    if stated and not any(abs(total - s) < 0.01 for s in stated):
                        print(
                            f"  注意 {year} {variant_name}：模块合计 {total}，原文总学分 {stated}",
                            file=sys.stderr,
                        )
                    entry: dict = {
                        "name": variant_name,
                        "total": total,
                        "modules": variant_modules,
                        "catalog": cat_idx,
                    }
                    probe_names = [x for x in (direction, title, variant_name) if x]
                    scoped_map: dict[str, object] = {}
                    for cn, cat, scope in scoped_entries:
                        if any(_scope_matches_major(scope, probe) for probe in probe_names):
                            add_catalog_mapping(scoped_map, cn, cat)
                    if scoped_map:
                        entry["scoped"] = scoped_map
                    majors.append(entry)
        return majors, catalogs
    finally:
        pdf.close()


def build() -> dict:
    years: dict[str, dict] = {}
    for year in SOURCES:
        pdf = open_plan_pdf(year)
        if pdf is None:
            raise FileNotFoundError(f"{year} 大类培养方案缺失")
        sys_idxs = [
            i for i, p in enumerate(pdf.pages) if i >= 13 and COURSE_MAP in (p.extract_text() or "")
        ]
        starts = major_pages(pdf)
        block_first_goal: dict[int, int] = {}
        for bidx, s in enumerate(sys_idxs):
            nxt = sys_idxs[bidx + 1] if bidx + 1 < len(sys_idxs) else len(pdf.pages)
            in_block = [p for p, _ in starts if s <= p < nxt]
            block_first_goal[bidx] = in_block[0] if in_block else nxt
        block_data: list[tuple[dict[str, str], list[tuple[str, str, str]]]] = [
            extract_block_catalog(pdf, sys_idxs[bidx], block_first_goal[bidx])
            for bidx in range(len(sys_idxs))
        ]
        catalogs = [shared for shared, _ in block_data]

        majors: dict[str, dict] = {}
        for order, (page_idx, name) in enumerate(starts):
            next_idx = starts[order + 1][0] if order + 1 < len(starts) else len(pdf.pages)
            end = next_idx
            for probe in range(page_idx, next_idx):
                if probe > page_idx and any(mark in (pdf.pages[probe].extract_text() or "") for mark in STOP_MARKS):
                    end = probe + 1
                    break
            modules = collect_modules(pdf, page_idx, end)
            if not modules:
                continue
            key = name[:-2] if name.endswith("专业") else name
            split_common(year, key, modules)
            bidx = max((i for i, s in enumerate(sys_idxs) if s <= page_idx), default=-1)
            scoped_entries = block_data[bidx][1] if bidx >= 0 else []

            def build_major_entry(major_name: str, major_modules: list[dict], major_total: float) -> dict:
                scoped_map: dict[str, object] = {}
                for cn, cat, scope in scoped_entries:
                    if _scope_matches_major(scope, major_name):
                        add_catalog_mapping(scoped_map, cn, cat)
                entry: dict = {
                    "name": major_name,
                    "total": major_total,
                    "modules": major_modules,
                }
                if bidx >= 0:
                    entry["catalog"] = bidx
                if scoped_map:
                    entry["scoped"] = scoped_map
                return entry

            if key == "数字经济":
                for label, rows in split_economics(modules, year):
                    total = sum(m["credits"] for m in rows)
                    majors[label] = build_major_entry(label, rows, total)
                continue
            total = round(sum(m["credits"] for m in modules), 2)
            if key in majors:
                raise ValueError(f"{year} 第 {page_idx + 1} 页专业重名：{key}，请核对学院")
            majors[key] = build_major_entry(key, modules, total)
        top_path = TOP_SOURCES.get(year)
        if top_path is not None:
            extra_majors, extra_catalogs = build_top(year, top_path)
            offset = len(catalogs)
            for entry in extra_majors:
                idx = entry.get("catalog")
                if isinstance(idx, int):
                    entry["catalog"] = offset + idx
            catalogs.extend(extra_catalogs)
            base_names = set(majors.keys())
            for entry in extra_majors:
                name = entry["name"]
                if name in base_names:
                    raise ValueError(f"{year} 拔尖方案与普通方案重名：{name}")
                majors[name] = entry
            print(f"{year}: 追加 {len(extra_majors)} 个拔尖/双学位方案", file=sys.stderr)
        years[year] = {"majors": list(majors.values()), "catalogs": catalogs}
        print(f"{year}: {len(majors)} 个专业", file=sys.stderr)
        pdf.close()
    return {"years": years}


def main() -> None:
    plan = build()
    issues = list(credit_issues(plan))
    if issues:
        report = ROOT / "build" / "curriculum_credit_review.csv"
        report.parent.mkdir(parents=True, exist_ok=True)
        with report.open("w", encoding="utf-8-sig", newline="") as out:
            writer = csv.writer(out)
            writer.writerow(["年级", "专业", "模块", "提取的模块学分", "明细合计", "提取的子项学分"])
            writer.writerows(issues)
        raise SystemExit(f"{len(issues)} 处学分差异待核对，未覆盖已有数据。详见 {report}")
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(plan, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    (ROOT / "frontend" / OUT.relative_to(ROOT)).write_bytes(OUT.read_bytes())
    print(f"写入 {OUT}（{OUT.stat().st_size} 字节）", file=sys.stderr)


if __name__ == "__main__":
    main()
