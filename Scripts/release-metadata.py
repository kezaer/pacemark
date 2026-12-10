#!/usr/bin/env python3
"""Read and compare Sparkle feeds and write inline release notes."""
import html
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
ET.register_namespace("sparkle", SPARKLE[1:-1])


def releases(path):
    entries = ET.parse(path).findall("./channel/item")
    if not entries:
        raise ValueError("empty appcast")
    for item in entries:
        build = int(item.findtext(SPARKLE + "version", ""))
        if build < 1:
            raise ValueError("appcast build must be positive")
        yield build, item


def latest(path):
    return max(releases(path), key=lambda entry: entry[0])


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
    except (ValueError, OSError, ET.ParseError) as error:
        sys.exit(f"Release metadata: {error}")
