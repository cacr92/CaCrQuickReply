#!/usr/bin/python3 -I
"""Compare xcresulttool's test tree to the worktree snapshot, including skipped tests."""

import json
import re
import sys
from pathlib import Path


def walk(nodes):
    for node in nodes:
        yield node
        yield from walk(node.get("children", []))


def command_output(section):
    command = section.get("commandInvocationDetails", {})
    yield from command.get("emittedOutput", "").splitlines()
    for child in section.get("subsections", []):
        yield from command_output(child)


def test_cases(source):
    tree = json.loads(source.read_text())
    for node in walk(tree.get("testNodes", [])):
        if node.get("nodeType") != "Test Case":
            continue
        name = node.get("nodeIdentifier") or node["name"]
        name = name.removesuffix("()")
        if "/" not in name:
            name = "QuickReplyUITests/" + name
        if name.count("/") == 1:
            name = "QuickReplyUITests/" + name
        yield name, node


def report(directory, status):
    expected = json.loads((directory / "expected.json").read_text())
    source = directory / "tests.json"
    cases = {}
    warnings = {}
    # A launch retry replaces the verdict, but diagnostics from every attempt still matter.
    for path in [*sorted(directory.glob("attempt-*.json")), source]:
        if not path.is_file():
            continue
        for name, node in test_cases(path):
            for child in walk(node.get("children", [])):
                if child["nodeType"].endswith("Warning") and child["name"] not in warnings.get(name, ()):
                    warnings.setdefault(name, []).append(child["name"])
                    print("Xcode 警告", path.name, name, child["name"])
            if path != source:
                continue
            reason = [child["name"] for child in walk(node.get("children", []))
                      if child["nodeType"] in ("Failure Message", "Skip Message")]
            if name in cases:
                cases[name] = ("重复", [])
            else:
                cases[name] = (node.get("result", "unknown"), reason)

    # The test tree groups runtime issues and omits warnings from build-for-testing.
    build = directory / "build.json"
    if build.is_file():
        result = json.loads(build.read_text())
        for field in ("warning", "analyzerWarning"):
            count = result.get(field + "Count", 0)
            issues = [issue["message"] for issue in result.get(field + "s", [])]
            if count or issues:
                warnings[field] = issues or [f"{count} 条未展开的诊断"]
                print("Xcode 构建警告", field, *warnings[field])
    warning = re.compile(r"\bwarning:|\[(?:[\w.]+:)?warn(?:once|ing)?\]", re.I)
    for log in [directory / "build-log.json", directory / "guest.log",
                *directory.glob("run-*.log"), *directory.glob("console-*.log")]:
        if not log.is_file():
            continue
        with log.open(errors="replace") as stream:
            lines = command_output(json.load(stream)) if log.suffix == ".json" else stream
            diagnostics = [line.strip() for line in lines if warning.search(line)]
        if diagnostics:
            warnings[log.name] = diagnostics
            print("Xcode 警告", log.name, len(diagnostics), diagnostics[0])

    summary = {"runnerExitCode": status, "passed": [], "skipped": [], "failed": [], "missing": []}
    for name in sorted(set(expected).union(cases)):
        result, reason = cases.get(name, ("未执行", []))
        if name not in expected:
            result = "未选择的用例"
        category = {"Passed": "passed", "Skipped": "skipped", "未执行": "missing"}.get(result, "failed")
        summary[category].append(name)
        if category != "passed":
            print(result, name, *reason)
    summary["cases"] = cases
    summary["warnings"] = warnings
    if status or warnings or not expected or summary["missing"] or summary["failed"]:
        summary["exitCode"] = 1
    else:
        summary["exitCode"] = 3 if summary["skipped"] else 0
    (directory / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    print("UI 测试  通过 %d  失败 %d  跳过 %d  未执行 %d" % tuple(
        len(summary[key]) for key in ("passed", "failed", "skipped", "missing")))
    return summary["exitCode"]


if __name__ == "__main__":
    sys.exit(report(Path(sys.argv[1]), int(sys.argv[2])))
