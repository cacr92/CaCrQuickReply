#!/usr/bin/python3 -I
"""Compare xcresulttool's test tree to the worktree snapshot, including skipped tests."""

import json
import sys
from pathlib import Path


def walk(nodes):
    for node in nodes:
        yield node
        yield from walk(node.get("children", []))


def report(directory, status):
    expected = json.loads((directory / "expected.json").read_text())
    source = directory / "tests.json"
    tree = json.loads(source.read_text()) if source.is_file() else {}
    cases = {}
    for node in walk(tree.get("testNodes", [])):
        if node.get("nodeType") != "Test Case":
            continue
        name = node.get("nodeIdentifier") or node["name"]
        name = name.removesuffix("()")
        if "/" not in name:
            name = "QuickReplyUITests/" + name
        if name.count("/") == 1:
            name = "QuickReplyUITests/" + name
        reason = [child["name"] for child in walk(node.get("children", []))
                  if child["nodeType"] in ("Failure Message", "Skip Message")]
        if name in cases:
            cases[name] = ("重复", [])
        else:
            cases[name] = (node.get("result", "unknown"), reason)

    summary = {"exitCode": status, "passed": [], "skipped": [], "failed": [], "missing": []}
    for name in sorted(set(expected).union(cases)):
        result, reason = cases.get(name, ("未执行", []))
        if name not in expected:
            result = "未选择的用例"
        category = {"Passed": "passed", "Skipped": "skipped", "未执行": "missing"}.get(result, "failed")
        summary[category].append(name)
        if category != "passed":
            print(result, name, *reason)
    summary["cases"] = cases
    (directory / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    print("UI 测试  通过 %d  失败 %d  跳过 %d  未执行 %d" % tuple(
        len(summary[key]) for key in ("passed", "failed", "skipped", "missing")))
    if status or not expected or summary["missing"] or summary["failed"]:
        return 1
    return 3 if summary["skipped"] else 0


if __name__ == "__main__":
    sys.exit(report(Path(sys.argv[1]), int(sys.argv[2])))
