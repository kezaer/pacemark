"""Check Sparkle version ordering, notes, and promotion on both platforms."""
from contextlib import redirect_stderr
import hashlib
import io
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

SCRIPT = Path(__file__).with_name("release-metadata.py")
RETRY = SCRIPT.with_name("release-retry.py")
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
        live, cache = self.root / "live.xml", self.root / "cache"

        def git_and_gh(argv, **kwargs):
            if argv[0] == "git":
                return "v1.0.1\ttag\t53\nv1.0.2\ttag\t54\nv1.0.3\ttag\t55\n"
            self.assertTrue(argv[-1].endswith("/assets/42"))
            return appcast.read_bytes()

        with patch.object(subprocess, "check_output", side_effect=git_and_gh):
            self.assertEqual(highest("fixture/repo", inventory, "v1.0.3", live, cache), 54)
            self.assertEqual(highest("fixture/repo", inventory, "v1.0.2", live, cache), 55)
            contents[0][0]["assets"] = contents[1][0]["assets"]
            inventory.write_text(json.dumps(contents))
            feed(appcast, 57)
            self.assertEqual(highest("fixture/repo", inventory, "v1.0.3", live, cache), 57)
            contents[0][0]["assets"] = []
            contents[0][0]["tag_name"] = "v1.0.9"
            inventory.write_text(json.dumps(contents))
            with self.assertRaisesRegex(ValueError, "v1.0.9 has no build"):
                highest("fixture/repo", inventory, "v1.0.3", live, cache)

    def test_published_builds_use_existing_evidence_and_cache_by_asset_id(self):
        inventory, live, appcast, cache = (self.root / name for name in ("releases.json", "live.xml", "asset.xml", "cache"))
        feed(live, 8, 42)
        feed(appcast, 4, 59)
        entries = [{"tag_name": tag, "draft": False, "assets": [
            {"name": "appcast.xml", "state": "uploaded", "id": asset_id},
        ]} for tag, asset_id in (("v1.0.2", 11), ("v2.0.8", 12), ("v1.0.1", 13))]
        inventory.write_text(json.dumps([entries]))
        highest = runpy.run_path(str(SCRIPT))["highest_build"]
        calls = []

        def git_and_gh(argv, **kwargs):
            if argv[0] == "git":
                return "v1.0.2\ttag\t39\n"
            calls.append(argv[-1].rsplit("/", 1)[-1])
            if len(calls) <= 2 and calls[-1] == "13":
                raise subprocess.CalledProcessError(1, argv)
            return appcast.read_bytes()

        with (patch.object(subprocess, "check_output", side_effect=git_and_gh),
              patch("time.sleep"), redirect_stderr(io.StringIO())):
            self.assertEqual(highest("fixture/repo", inventory, "v2.0.100", live, cache), 59)
            self.assertEqual(highest("fixture/repo", inventory, "v2.0.100", live, cache), 59)
            self.assertEqual(calls, ["13"] * 3)
            entries[-1]["assets"][0]["id"] = 14
            inventory.write_text(json.dumps([entries]))
            feed(appcast, 5)
            self.assertEqual(highest("fixture/repo", inventory, "v2.0.100", live, cache), 42)
            self.assertEqual(calls, ["13"] * 3 + ["14"])

    def shim(self, name, script):
        path = self.root / "bin" / name
        path.parent.mkdir(exist_ok=True)
        path.write_text("#!/bin/bash\n" + script)
        path.chmod(0o755)

    def shim_environment(self):
        return {**os.environ, "PATH": f"{self.root / 'bin'}:{os.environ['PATH']}", "FIXTURE": str(self.root)}

    def test_reads_retry_and_discard_partial_stdout(self):
        for command in ("gh", "curl"):
            self.shim(command, '''
counter="$FIXTURE/${0##*/}.calls"
printf 'call\n' >> "$counter"
if (( $(wc -l < "$counter") < 3 )); then
    echo partial
    exit 35
fi
echo complete
''')
        retry_read = runpy.run_path(str(RETRY))["retry_read"]
        for argv in (("gh", "api", "fixture"), ("curl", "https://example.invalid")):
            with patch.dict(os.environ, self.shim_environment()), patch("time.sleep") as backoff:
                with redirect_stderr(io.StringIO()) as log:
                    self.assertEqual(retry_read(*argv), b"complete\n")
                self.assertEqual(backoff.call_count, 2)
                self.assertEqual(log.getvalue().count("retrying"), 2)
                self.assertEqual((self.root / f"{argv[0]}.calls").read_text().splitlines(), ["call"] * 3)

    def test_publish_attempts_a_failed_release_create_once(self):
        scripts = self.root / "Scripts"
        scripts.mkdir()
        for name in ("release.sh", "release-common.sh", RETRY.name):
            shutil.copy(SCRIPT.with_name(name), scripts / name)
        out = self.root / "dist/v1.0.0"
        out.mkdir(parents=True)
        name = "Pacemark-1.0.0.dmg"
        (out / name).write_bytes(b"fixture")
        (out / f"{name}.sha256").write_text(f"{hashlib.sha256(b'fixture').hexdigest()}  {name}\n")
        work = self.root / ".xcode-derived/release/v1.0.0/fixture-head"
        work.mkdir(parents=True)
        (work / "notes.md").write_text("Fixture notes\n")
        self.shim("git", '''
case "$1" in
    rev-parse) echo fixture-head ;;
    remote) echo https://github.com/kezaer/pacemark ;;
    ls-remote) printf 'fixture-head\trefs/tags/v1.0.0\n' ;;
    cat-file) echo tag ;;
    for-each-ref) echo 2 ;;
    diff|merge-base) ;;
    *) exit 97 ;;
esac
''')
        self.shim("openssl", 'if [[ $1 == version ]]; then echo "OpenSSL 3.0.0"; fi\n')
        self.shim("curl", 'printf 404\n')
        self.shim("python3", '''
case "$2" in
    Scripts/release-retry.py) exec "$FIXTURE_PYTHON" "$@" ;;
    Scripts/release-metadata.py) echo 2 ;;
esac
''')
        self.shim("gh", '''
printf '%s\n' "$*" >> "$FIXTURE/gh.calls"
case "$1 $2" in
    'api repos/kezaer/pacemark/releases?per_page=100') echo '[[]]' ;;
    'release create') exit 35 ;;
    *) exit 97 ;;
esac
''')
        result = subprocess.run(["/bin/bash", str(scripts / "release.sh"), "publish", "v1.0.0"],
                                cwd=self.root, capture_output=True, text=True, env={
                                    **self.shim_environment(), "FIXTURE_PYTHON": sys.executable,
                                    "PACEMARK_RELEASE_LOCKED": str(self.root),
                                    "PACEMARK_PROMOTE_VERIFIED_LOCALLY": "0",
                                    "OPENSSL": str(self.root / "bin/openssl"),
                                })
        self.assertEqual(result.returncode, 35, result.stderr)
        calls = (self.root / "gh.calls").read_text().splitlines()
        self.assertEqual(len(calls), 2)
        self.assertTrue(calls[0].startswith("api "))
        self.assertTrue(calls[1].startswith("release create "))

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
