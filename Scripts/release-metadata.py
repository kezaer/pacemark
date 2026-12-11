#!/usr/bin/env python3
"""Read and compare Sparkle feeds and write inline release notes."""
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import html
import json
from pathlib import Path
import re
import runpy
import subprocess
import sys
from tempfile import NamedTemporaryFile
import xml.etree.ElementTree as ET

SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
PACEMARK = "{https://github.com/kezaer/pacemark}"
ET.register_namespace("sparkle", SPARKLE[1:-1])
ET.register_namespace("pacemark", PACEMARK[1:-1])
retry_read = runpy.run_path(str(Path(__file__).with_name("release-retry.py")))["retry_read"]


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


def highest_build(repo, inventory, unpushed_tag, live_feed, cache):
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

    live_feed = Path(live_feed)
    live_entries = list(releases(ET.parse(live_feed))) if live_feed.is_file() else []
    deployed = {"v" + item.findtext(SPARKLE + "shortVersionString", "") for _, item in live_entries}
    live_build = max((build for build, _ in live_entries), default=0)
    cache = Path(cache)
    cache.mkdir(parents=True, exist_ok=True)

    def release_build(release):
        tag = release["tag_name"]
        stamped = annotated.get(tag, 0)
        appcast = next((asset for asset in release["assets"]
                        if asset["name"] == "appcast.xml" and asset["state"] == "uploaded"), None)
        if appcast is None:
            if stamped or (not release["draft"] and tag in deployed):
                return stamped
            raise ValueError(f"GitHub release {tag} has no build in its tag or an uploaded appcast")
        asset_id = appcast["id"]
        if type(asset_id) is not int or asset_id < 1:
            raise ValueError(f"GitHub release {tag} has an invalid appcast asset ID")
        label = f"GitHub release {tag} appcast asset {asset_id}"
        digest = re.fullmatch(r"sha256:([a-fA-F0-9]{64})", appcast.get("digest") or "")
        checksum = digest[1].lower() if digest else None
        cache_entry = cache / f"{checksum}.xml" if checksum else None
        data = None
        if cache_entry is not None:
            try:
                cached = cache_entry.read_bytes()
            except OSError:
                pass
            else:
                if sha256(cached).hexdigest() == checksum:
                    data = cached
        fetched = data is None
        if fetched:
            try:
                data = retry_read(
                    "gh", "api", "-H", "Accept: application/octet-stream",
                    f"repos/{repo}/releases/assets/{asset_id}", timeout=25,
                )
            except (OSError, subprocess.SubprocessError) as error:
                raise ValueError(f"{label} could not be downloaded: {error}") from error
            if checksum and sha256(data).hexdigest() != checksum:
                raise ValueError(f"{label} does not match its inventory SHA-256")
        try:
            build = max(build for build, _ in releases(ET.fromstring(data)))
        except (ET.ParseError, ValueError) as error:
            raise ValueError(f"{label} has an invalid appcast: {error}") from error
        if fetched and cache_entry is not None:
            with NamedTemporaryFile(dir=cache, delete=False) as temporary:
                temporary.write(data)
            Path(temporary.name).replace(cache_entry)
        return max(stamped, build)

    reserved = max((build for tag, build in annotated.items() if tag != unpushed_tag), default=0)
    with ThreadPoolExecutor(max_workers=4) as pool:
        return max(reserved, live_build, max(pool.map(release_build, paged(inventory)), default=0))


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
        feed, notes, revision = args
        tree = ET.parse(feed)
        item, = tree.findall("./channel/item")
        description = item.find("description")
        if description is None:
            description = ET.SubElement(item, "description")
        description.text = notes_html(Path(notes).read_text())
        ET.SubElement(item, PACEMARK + "sourceRevision").text = revision
        tree.write(feed, encoding="utf-8", xml_declaration=True)
    else:
        raise ValueError(f"unknown metadata command {command}")


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except (ValueError, OSError, KeyError, ET.ParseError, subprocess.SubprocessError) as error:
        sys.exit(f"Release metadata: {error}")
