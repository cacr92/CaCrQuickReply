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


def test_cases(tree):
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


def no_case_started(tree):
    # A failed or partial export cannot prove that replaying the batch is safe.
    if not isinstance(tree, dict) or not isinstance(tree.get("testNodes"), list):
        return False
    for node in walk(tree["testNodes"]):
        if (not isinstance(node, dict) or not isinstance(node.get("nodeType"), str)
                or not isinstance(node.get("children", []), list)
                or node["nodeType"].startswith("Test Case")):
            return False
    return True


def nonempty(path):
    return not path.is_symlink() and path.is_file() and path.stat().st_size > 0


def artifacts(directory):
    # Any trace of a retry requires the evidence for both runs, even if one tree was lost.
    second = ("run-2.log", "console-2.log", "attempt-2.json", "tests-2.xcresult")
    attempts = 2 if any((directory / name).exists() for name in second) else 1
    errors = set()
    logs = ["guest.log"]
    trees = []
    for attempt in range(1, attempts + 1):
        logs.extend((f"run-{attempt}.log", f"console-{attempt}.log"))
        trees.append(f"attempt-{attempt}.json")
        bundle = directory / f"tests-{attempt}.xcresult"
        if bundle.is_symlink() or not bundle.is_dir():
            errors.add(bundle.name)
            continue
        if not nonempty(bundle / "Info.plist"):
            errors.add(f"{bundle.name}/Info.plist")
        data = bundle / "Data"
        if data.is_symlink() or not data.is_dir() or not any(nonempty(path) for path in data.iterdir()):
            errors.add(f"{bundle.name}/Data")

    documents = {}
    for name in ["expected.json", "build.json", "build-log.json", *trees, "tests.json"]:
        path = directory / name
        try:
            value = json.loads(path.read_text()) if nonempty(path) else None
        except (OSError, ValueError):
            value = None
        if name == "expected.json":
            valid = isinstance(value, list) and value and all(isinstance(item, str) for item in value)
        elif name in trees or name == "tests.json":
            valid = isinstance(value, dict) and isinstance(value.get("testNodes"), list)
        else:
            valid = isinstance(value, dict) and bool(value)
        if valid:
            documents[name] = value
        else:
            errors.add(name)
    for name in logs:
        if not nonempty(directory / name):
            errors.add(name)
    if ("tests.json" in documents and trees[-1] in documents
            and documents["tests.json"] != documents[trees[-1]]):
        errors.add("tests.json")
    return documents, trees, logs, errors


def report(directory, status):
    documents, trees, logs, errors = artifacts(directory)
    if len(trees) > 1 and not no_case_started(documents.get(trees[0])):
        errors.add(trees[0])
        print("无法确认首轮未执行用例，拒绝使用重试结果", trees[0])
    expected = documents.get("expected.json", [])
    cases = {}
    warnings = {}
    # Only count the final cases, but keep diagnostics from every attempt.
    for path in [*trees, "tests.json"]:
        for name, node in test_cases(documents.get(path, {})):
            for child in walk(node.get("children", [])):
                if child["nodeType"].endswith("Warning") and child["name"] not in warnings.get(name, ()):
                    warnings.setdefault(name, []).append(child["name"])
                    print("Xcode 警告", path, name, child["name"])
            if path != "tests.json":
                continue
            reason = [child["name"] for child in walk(node.get("children", []))
                      if child["nodeType"] in ("Failure Message", "Skip Message")]
            if name in cases:
                cases[name] = ("重复", [])
            else:
                cases[name] = (node.get("result", "unknown"), reason)

    # The test tree groups runtime issues and omits warnings from build-for-testing.
    if "build.json" in documents:
        result = documents["build.json"]
        for field in ("warning", "analyzerWarning"):
            count = result.get(field + "Count", 0)
            issues = [issue["message"] for issue in result.get(field + "s", [])]
            if count or issues:
                warnings[field] = issues or [f"{count} 条未展开的诊断"]
                print("Xcode 构建警告", field, *warnings[field])
    warning = re.compile(r"\bwarning:|\[(?:[\w.]+:)?warn(?:once|ing)?\]", re.I)
    for log in ["build-log.json", *logs]:
        if log in errors:
            continue
        if log == "build-log.json":
            diagnostics = [line.strip() for line in command_output(documents[log]) if warning.search(line)]
        else:
            with (directory / log).open(errors="replace") as stream:
                diagnostics = [line.strip() for line in stream if warning.search(line)]
        if diagnostics:
            warnings[log] = diagnostics
            print("Xcode 警告", log, len(diagnostics), diagnostics[0])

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
    summary["artifactErrors"] = sorted(errors)
    if errors:
        print("缺失、损坏或不一致的验收文件", *sorted(errors))
    if status or errors or warnings or not expected or summary["missing"] or summary["failed"]:
        summary["exitCode"] = 1
    else:
        summary["exitCode"] = 3 if summary["skipped"] else 0
    (directory / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    print("UI 测试  通过 %d  失败 %d  跳过 %d  未执行 %d" % tuple(
        len(summary[key]) for key in ("passed", "failed", "skipped", "missing")))
    return summary["exitCode"]


if __name__ == "__main__":
    if sys.argv[1] == "--no-case-started":
        try:
            first = json.loads(Path(sys.argv[2]).read_text())
        except (OSError, ValueError):
            sys.exit("无法读取首轮测试树，禁止重试。")
        if not no_case_started(first):
            sys.exit("首轮已有用例记录或测试树不完整，禁止重试。")
        sys.exit(0)
    sys.exit(report(Path(sys.argv[1]), int(sys.argv[2])))
