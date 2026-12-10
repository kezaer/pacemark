"""Check Sparkle version ordering, notes, and promotion on both platforms."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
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
