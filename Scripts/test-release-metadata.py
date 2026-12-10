"""Check Sparkle version ordering, notes, and promotion on both platforms."""
import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

SCRIPT = Path(__file__).with_name("release-metadata.py")
NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def feed(path, *builds):
    root = ET.Element("rss")
    channel = ET.SubElement(root, "channel")
    for build in builds:
        item = ET.SubElement(channel, "item")
        ET.SubElement(item, NS + "version").text = str(build)
        ET.SubElement(item, NS + "shortVersionString").text = f"2.0.{build}"
        ET.SubElement(item, "enclosure", {NS + "edSignature": "fixture"})
    ET.ElementTree(root).write(path)


class MetadataTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def metadata(self, *args, check=True):
        return subprocess.run([sys.executable, "-I", str(SCRIPT), *map(str, args)],
                              capture_output=True, text=True, check=check)

    def test_reads_the_highest_build_and_its_tag(self):
        old = self.root / "old.xml"
        feed(old, 7, 42, 20)
        self.assertEqual(self.metadata("build", old).stdout.strip(), "42")
        self.assertEqual(self.metadata("previous-tag", old).stdout.strip(), "v2.0.42")

    def test_only_a_higher_build_or_the_same_file_can_promote(self):
        old, new = self.root / "old.xml", self.root / "new.xml"
        feed(old, 22, 5)
        self.metadata("monotonic", old, old)
        for builds in ((21,), (22,)):
            feed(new, *builds)
            self.assertIn("equal or higher", self.metadata("monotonic", old, new, check=False).stderr)
        feed(new, 23)
        self.metadata("monotonic", old, new)

    def test_version_cannot_regress_while_the_build_increases(self):
        self.metadata("newer-version", "1.9.1", "1.10.0")
        self.assertIn("must be newer", self.metadata("newer-version", "1.10.0", "1.9.1", check=False).stderr)

    def test_required_jobs_follow_the_ruleset_and_use_the_latest_result(self):
        rules, statuses, checks = (self.root / name for name in ("rules.json", "statuses.json", "checks.json"))
        rules.write_text(json.dumps({"rules": [{"type": "required_status_checks", "parameters": {
            "required_status_checks": [{"context": "compile"}, {"context": "mac"}],
        }}]}))
        completed = {"name": "compile", "status": "completed", "conclusion": "success",
                     "started_at": "2026-12-11T00:00:00Z", "completed_at": "2026-12-11T00:01:00Z"}
        checks.write_text(json.dumps([{"check_runs": [completed]}, {"check_runs": [{**completed, "name": "mac"}]}]))
        statuses.write_text(json.dumps([{"statuses": []}]))
        self.metadata("checks", rules, statuses, checks)
        statuses.write_text(json.dumps([{"statuses": [{"context": "compile", "state": "failure",
                                                       "updated_at": "2026-12-11T00:02:00Z"}]}]))
        self.assertIn("compile: failure", self.metadata("checks", rules, statuses, checks, check=False).stderr)
        statuses.write_text(json.dumps([{"statuses": [{"context": "compile", "state": "success",
                                                       "updated_at": "2026-12-11T00:03:00Z"}]}]))
        checks.write_text(json.dumps([{"check_runs": [{**completed, "name": "mac"}]}]))
        self.metadata("checks", rules, statuses, checks)

    def test_highest_build_counts_drafts_legacy_appcasts_and_reserved_tags(self):
        inventory = self.root / "releases.json"
        contents = [[{"tag_name": "v1.0.1", "draft": True, "assets": []}],
                    [{"tag_name": "v1.0.0", "draft": False, "assets": [
                        {"name": "appcast.xml", "state": "uploaded", "id": 42},
                    ]}]]
        inventory.write_text(json.dumps(contents))
        appcast = self.root / "legacy.xml"
        feed(appcast, 52, 48)
        highest = runpy.run_path(str(SCRIPT))["highest_build"]

        def git_and_gh(argv, **kwargs):
            if argv[0] == "git":
                return "v1.0.1\ttag\t53\nv1.0.2\ttag\t54\nv1.0.3\ttag\t55\n"
            self.assertTrue(argv[-1].endswith("/assets/42"))
            return appcast.read_bytes()

        with patch.object(subprocess, "check_output", side_effect=git_and_gh):
            self.assertEqual(highest("fixture/repo", inventory, "v1.0.3"), 54)
            self.assertEqual(highest("fixture/repo", inventory, "v1.0.2"), 55)
            contents[0][0]["assets"] = contents[1][0]["assets"]
            inventory.write_text(json.dumps(contents))
            feed(appcast, 57)
            self.assertEqual(highest("fixture/repo", inventory, "v1.0.3"), 57)
            contents[0][0]["assets"] = []
            contents[0][0]["tag_name"] = "v1.0.9"
            inventory.write_text(json.dumps(contents))
            with self.assertRaisesRegex(ValueError, "v1.0.9 has no build"):
                highest("fixture/repo", inventory, "v1.0.3")

    def test_inline_notes_are_escaped_and_preserve_enclosure_metadata(self):
        notes, new = self.root / "notes.md", self.root / "new.xml"
        notes.write_text("## Changes\n- Fix <script>alert(1)</script>\n- Save A & B\n")
        feed(new, 23)
        self.metadata("notes", new, notes)
        item = ET.parse(new).find("./channel/item")
        self.assertEqual(item.find("enclosure").get(NS + "edSignature"), "fixture")
        self.assertEqual(item.findtext("description"), "\n".join((
            "<h2>Changes</h2>", "<ul>", "<li>Fix &lt;script&gt;alert(1)&lt;/script&gt;</li>",
            "<li>Save A &amp; B</li>", "</ul>")))


if __name__ == "__main__":
    unittest.main()
