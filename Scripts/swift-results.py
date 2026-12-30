"""Cross-check Swift Testing's xUnit results against SwiftPM discovery and the package manifest."""

import json
import re
import sys
import xml.etree.ElementTree as ET
from collections import Counter
from pathlib import Path


def verify(directory, log):
    manifest = json.loads((directory / "manifest.json").read_text())
    targets = {t["name"] for t in manifest["targets"] if t["type"] == "test"}
    expected = (directory / "tests.txt").read_text().splitlines()
    sizes = Counter(name.partition(".")[0] for name in expected)
    if not targets or set(sizes) != targets or len(expected) != len(set(expected)):
        raise ValueError(f"清单目标 {sorted(targets)} 与用例列表不符或有重复项 {sizes}")

    actual = []
    seen = set()
    root = ET.parse(directory / "results.xml").getroot()
    if root.tag != "testsuites":
        raise ValueError("xUnit 缺少 testsuites")
    for suite in root:
        cases = suite.findall("testcase")
        if (suite.tag != "testsuite" or not cases or int(suite.attrib["tests"]) != len(cases)
                or any(int(suite.attrib[key]) for key in ("errors", "failures", "skipped"))):
            raise ValueError(f"测试包结果不完整或有失败、跳过 {suite.attrib}")
        modules = set()
        for case in cases:
            if any(child.tag in {"error", "failure", "skipped"} for child in case):
                raise ValueError(f"用例未通过 {case.attrib}")
            owner = case.attrib["classname"]
            modules.add(owner.partition(".")[0])
            # Top-level functions have no enclosing suite in SwiftPM's list.
            actual.append(owner + ("/" if "." in owner else ".") + case.attrib["name"])
        if len(modules) != 1 or modules & seen:
            raise ValueError(f"测试包重复或混合 {sorted(modules)}")
        seen.update(modules)

    if Counter(actual) != Counter(expected):
        missing = sorted(set(expected) - set(actual))
        extra = sorted((Counter(actual) - Counter(expected)).elements())
        raise ValueError(f"缺失 {len(missing)} 项 {missing[:5]}，多出或重复 {len(extra)} 项 {extra[:5]}")
    summaries = re.findall(r"Test run with (\d+) tests? in \d+ suites? passed\b", log.read_text())
    if sorted(map(int, summaries)) != sorted(sizes.values()):
        raise ValueError(f"通过汇总 {summaries} 与测试包用例数 {sizes} 不符")
    print(f"已核对 {len(targets)} 个 Swift Testing 目标，共 {len(actual)} 项。")


if __name__ == "__main__":
    try:
        verify(Path(sys.argv[1]), Path(sys.argv[2]))
    except (OSError, ValueError, KeyError, ET.ParseError) as error:
        sys.exit(f"测试未完整运行：{error}（结果目录 {sys.argv[1]}）")
