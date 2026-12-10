#!/usr/bin/env python3
"""Read and compare Sparkle feeds and write inline release notes."""
from concurrent.futures import ThreadPoolExecutor
import html
import json
from pathlib import Path
import re
import runpy
import subprocess
import sys
import xml.etree.ElementTree as ET

SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
ET.register_namespace("sparkle", SPARKLE[1:-1])


def releases(root):
    entries = root.findall("./channel/item")
    if not entries:
        raise ValueError("empty appcast")
    for item in entries:
        build = int(item.findtext(SPARKLE + "version", ""))
        if build < 1:
            raise ValueError("appcast build must be positive")
        yield build, item


def latest(path):
    return max(releases(ET.parse(path)), key=lambda entry: entry[0])


def paged(path, key=None):
    pages = json.loads(Path(path).read_text())
    return [entry for page in pages for entry in (page[key] if key else page)]


def check_required(ruleset, statuses, checks):
    rules = json.loads(Path(ruleset).read_text())["rules"]
    required = list(dict.fromkeys(
        entry["context"] for rule in rules if rule["type"] == "required_status_checks"
        for entry in rule["parameters"]["required_status_checks"]
    ))
    if not required:
        raise ValueError("ruleset has no required status checks")
    ci = runpy.run_path(str(Path(__file__).with_name("ci_tool.py")))
    reports = ci["latest_reports"](required, paged(statuses, "statuses"), paged(checks, "check_runs"))
    problems = []
    for name, sources in reports.items():
        newest = max(sources.values(), key=lambda report: report["when"], default=None)
        state = newest["state"] if newest else "missing"
        if state != "success":
            problems.append(f"{name}: {state}")
    if problems:
        raise ValueError("required checks are not green: " + ", ".join(problems))


def highest_build(repo, inventory, unpushed_tag):
    tags = subprocess.check_output([
        "git", "for-each-ref", "--format=%(refname:short)%09%(objecttype)%09%(contents:trailers:key=Build,valueonly)",
        "refs/tags/v*",
    ], text=True)
    annotated = {}
    for line in tags.splitlines():
        name, _, rest = line.partition("\t")
        kind, _, build = rest.partition("\t")
        if kind == "tag" and re.fullmatch(r"v\d+\.\d+\.\d+", name) and re.fullmatch(r"[1-9]\d*", build):
            annotated[name] = int(build)

    def release_build(release):
        tag = release["tag_name"]
        stamped = annotated.get(tag, 0)
        appcast = next((asset for asset in release["assets"]
                        if asset["name"] == "appcast.xml" and asset["state"] == "uploaded"), None)
        if appcast is None:
            if stamped:
                return stamped
            raise ValueError(f"GitHub release {tag} has no build in its tag or an uploaded appcast")
        data = subprocess.check_output([
            "gh", "api", "-H", "Accept: application/octet-stream",
            f"repos/{repo}/releases/assets/{appcast['id']}",
        ], timeout=25)
        try:
            return max(stamped, max(build for build, _ in releases(ET.fromstring(data))))
        except (ET.ParseError, ValueError):
            if not stamped:
                raise
            return stamped

    reserved = max((build for tag, build in annotated.items() if tag != unpushed_tag), default=0)
    with ThreadPoolExecutor(max_workers=8) as pool:
        return max(reserved, max(pool.map(release_build, paged(inventory)), default=0))


def notes_html(notes):
    result = []
    in_list = False
    for line in notes.splitlines():
        bullet = line.startswith(("- ", "* "))
        if in_list and not bullet:
            result.append("</ul>")
        if bullet:
            if not in_list:
                result.append("<ul>")
            result.append(f"<li>{html.escape(line[2:])}</li>")
        elif heading := re.fullmatch(r"(#{1,6}) +(.+)", line):
            level = len(heading[1])
            result.append(f"<h{level}>{html.escape(heading[2])}</h{level}>")
        elif line.strip():
            result.append(f"<p>{html.escape(line)}</p>")
        in_list = bullet
    if in_list:
        result.append("</ul>")
    return "\n".join(result)


def main(command, *args):
    if command == "build":
        print(latest(args[0])[0])
    elif command == "previous-tag":
        _, item = latest(args[0])
        version = item.findtext(SPARKLE + "shortVersionString", "")
        if not re.fullmatch(r"\d+\.\d+\.\d+", version):
            raise ValueError(f"invalid appcast version {version!r}")
        print("v" + version)
    elif command == "newer-version":
        old, new = args
        if tuple(map(int, new.split("."))) <= tuple(map(int, old.split("."))):
            raise ValueError(f"release version {new} must be newer than {old}")
    elif command == "checks":
        check_required(*args)
    elif command == "highest-build":
        print(highest_build(*args))
    elif command == "monotonic":
        old, new = map(Path, args)
        if old.read_bytes() != new.read_bytes() and latest(new)[0] <= latest(old)[0]:
            raise ValueError("promotion would replace an equal or higher build")
    elif command == "notes":
        feed, notes = map(Path, args)
        tree = ET.parse(feed)
        item, = tree.findall("./channel/item")
        description = item.find("description")
        if description is None:
            description = ET.SubElement(item, "description")
        description.text = notes_html(notes.read_text())
        tree.write(feed, encoding="utf-8", xml_declaration=True)
    else:
        raise ValueError(f"unknown metadata command {command}")


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except (ValueError, OSError, KeyError, ET.ParseError, subprocess.SubprocessError) as error:
        sys.exit(f"Release metadata: {error}")
