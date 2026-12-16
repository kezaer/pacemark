"""Retry failed Swift Testing functions once, inside the preferences guard."""
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET


def swift_results(path):
    results = {}
    for case in ET.parse(path).iter("testcase"):
        name = case.attrib["classname"] + "/" + case.attrib["name"]
        if case.find("failure") is not None or case.find("error") is not None:
            results[name] = "Failed"
        elif case.find("skipped") is None:
            results.setdefault(name, "Passed")
    return results


def mac_results(path):
    output = subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "tests",
                                      "--path", str(path)])
    results = {}

    def visit(node):
        if node["nodeType"] == "Test Case":
            results[node["nodeIdentifier"]] = node["result"]
            return
        for child in node.get("children", []):
            visit(child)

    for root in json.loads(output)["testNodes"]:
        visit(root)
    return results


def run(command, directory):
    swift = command[:2] == ["swift", "test"]
    if not swift and not (command[0] == "xcodebuild" and command[-1] == "test"):
        raise ValueError("Expected swift test or xcodebuild test")
    read = swift_results if swift else mac_results

    def attempt(label, filters):
        path = directory / (label + (".xml" if swift else ".xcresult"))
        if swift:
            argv = [*command, "--xunit-output", str(path), *filters]
        else:
            # Replace the cold-host suite selector too. Xcode unions -only-testing arguments.
            args = [arg for arg in command if not filters or not arg.startswith("-only-testing:")]
            argv = [*args, "-resultBundlePath", str(path), *filters]
        status = subprocess.run(argv).returncode
        if swift:
            # SwiftPM reserves the requested path for XCTest, even for an empty run.
            testing = directory / (label + "-swift-testing.xml")
            if testing.exists():
                path = testing
        return status, path

    status, path = attempt("first", [])
    if status == 0 or not path.exists() or status != (1 if swift else 65):
        return status
    failed = sorted(name for name, result in read(path).items() if result == "Failed")
    if not failed:
        return status
    print("Retrying once: " + ", ".join(failed), flush=True)
    if swift:
        # Swift Testing can append source locations after the signature. Match
        # through the closing parenthesis and verify the executed names below.
        filters = ["--filter", "^(" + "|".join(map(re.escape, failed)) + ")"]
    else:
        filters = ["-only-testing:PacemarkAppTests/" + name for name in failed]
    status, path = attempt("retry", filters)
    if status:
        return status
    passed = {name for name, result in read(path).items() if result == "Passed"}
    if passed != set(failed):
        print("Retry did not pass exactly the selected tests", file=sys.stderr)
        return 1
    for name in failed:
        print("FLAKY: " + name)
    return 0


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="pacemark-retry-") as directory:
        sys.exit(run(sys.argv[1:], Path(directory)))
