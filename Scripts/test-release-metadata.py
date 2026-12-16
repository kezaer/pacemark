"""Check Sparkle version ordering, notes, and promotion on both platforms."""
from contextlib import redirect_stderr
import base64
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
PACEMARK = "{https://github.com/kezaer/pacemark}"


def feed(path, *builds):
    root = ET.Element("rss")
    channel = ET.SubElement(root, "channel")
    for build in builds:
        item = ET.SubElement(channel, "item")
        ET.SubElement(item, NS + "version").text = str(build)
        ET.SubElement(item, NS + "shortVersionString").text = f"2.0.{build}"
        ET.SubElement(item, "enclosure", {NS + "edSignature": "fixture"})
    ET.ElementTree(root).write(path)


def release_assets(directory, version, build, revision):
    directory.mkdir(parents=True, exist_ok=True)
    name = f"Pacemark-{version}.dmg"
    payload = b"signed bundle fixture"
    (directory / name).write_bytes(payload)
    (directory / f"{name}.sha256").write_text(f"{hashlib.sha256(payload).hexdigest()}  {name}\n")
    appcast = directory / "appcast.xml"
    feed(appcast, build)
    tree = ET.parse(appcast)
    item = tree.find("./channel/item")
    item.find(NS + "shortVersionString").text = version
    ET.SubElement(item, NS + "minimumSystemVersion").text = "15.0"
    ET.SubElement(item, PACEMARK + "sourceRevision").text = revision
    enclosure = item.find("enclosure")
    enclosure.set("url", f"https://github.com/kezaer/pacemark/releases/download/v{version}/{name}")
    enclosure.set("length", str(len(payload)))
    enclosure.set(NS + "edSignature", base64.b64encode(bytes(64)).decode())
    tree.write(appcast)
    return name



def real_git():
    """The plain git binary. A build runner's git wrapper can hang when the fixture proxy calls it."""
    return "/usr/bin/git" if os.access("/usr/bin/git", os.X_OK) else shutil.which("git")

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

    def test_replaced_published_appcast_uses_current_digest_and_verifies_cached_xml(self):
        inventory, live, appcast, cache = (self.root / name for name in ("releases.json", "live.xml", "asset.xml", "cache"))
        feed(live, 8, 40)
        asset = {"name": "appcast.xml", "state": "uploaded", "id": 42}
        entry = {"tag_name": "v2.0.40", "draft": False, "immutable": False, "assets": [asset]}
        highest = runpy.run_path(str(SCRIPT))["highest_build"]
        calls = []

        def update_inventory(*builds):
            feed(appcast, *builds)
            digest = hashlib.sha256(appcast.read_bytes()).hexdigest()
            asset["digest"] = f"sha256:{digest}"
            inventory.write_text(json.dumps([[entry]]))
            return cache / f"{digest}.xml"

        def git_and_gh(argv, **kwargs):
            if argv[0] == "git":
                return "v2.0.40\ttag\t40\n"
            calls.append(argv[-1].rsplit("/", 1)[-1])
            if len(calls) <= 2:
                raise subprocess.CalledProcessError(1, argv, stderr=b"unexpected EOF")
            return appcast.read_bytes()

        with (patch.object(subprocess, "check_output", side_effect=git_and_gh),
              patch("time.sleep"), redirect_stderr(io.StringIO())):
            update_inventory(39)
            self.assertEqual(highest("fixture/repo", inventory, "v2.0.100", live, cache), 40)
            self.assertEqual(calls, ["42"] * 3)

            cached = update_inventory(60, 55)
            self.assertEqual(highest("fixture/repo", inventory, "v2.0.100", live, cache), 60)
            self.assertEqual(cached.read_bytes(), appcast.read_bytes())
            self.assertEqual(highest("fixture/repo", inventory, "v2.0.100", live, cache), 60)
            self.assertEqual(calls, ["42"] * 4)

            feed(cached, 12)
            self.assertEqual(highest("fixture/repo", inventory, "v2.0.100", live, cache), 60)
            self.assertEqual(cached.read_bytes(), appcast.read_bytes())
            self.assertEqual(calls, ["42"] * 5)

            cached.unlink()
            feed(appcast, 61)
            with self.assertRaisesRegex(ValueError, "v2.0.40 appcast asset 42.*SHA-256"):
                highest("fixture/repo", inventory, "v2.0.100", live, cache)
            self.assertFalse(cached.exists())
            self.assertEqual(calls, ["42"] * 6)

            asset.pop("digest")
            inventory.write_text(json.dumps([[entry]]))
            self.assertEqual(highest("fixture/repo", inventory, "v2.0.100", live, cache), 61)
            feed(appcast, 62)
            self.assertEqual(highest("fixture/repo", inventory, "v2.0.100", live, cache), 62)
            self.assertEqual(calls, ["42"] * 8)

    def test_malformed_or_unreadable_draft_appcast_fails_even_with_annotated_build(self):
        inventory = self.root / "releases.json"
        inventory.write_text(json.dumps([[{"tag_name": "v1.0.1", "draft": True, "assets": [
            {"name": "appcast.xml", "state": "uploaded", "id": 42},
        ]}]]))
        highest = runpy.run_path(str(SCRIPT))["highest_build"]
        for data in (b"<rss><channel>", b"<rss><channel /></rss>", OSError("offline")):
            with (self.subTest(data=data),
                  patch.object(subprocess, "check_output", side_effect=["v1.0.1\ttag\t40\n", data]),
                  self.assertRaisesRegex(ValueError, "v1.0.1 appcast asset 42")):
                highest("fixture/repo", inventory, "v2.0.100", self.root / "live.xml", self.root / "cache")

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
    echo 'unexpected EOF' >&2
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

    def test_retries_http_429_and_5xx_but_stops_on_permanent_and_auth_failures(self):
        retry_read = runpy.run_path(str(RETRY))["retry_read"]
        cases = (("gh", 1, b"gh: rate limited (HTTP 429)", True),
                 ("gh", 1, b"gh: upstream failed (HTTP 502)", True),
                 ("curl", 22, b"curl: (22) The requested URL returned error: 503", True),
                 ("curl", 22, b"curl: (22) The requested URL returned error: 429", True),
                 ("git", 128, b"error: RPC failed; curl 92 HTTP/2 stream 5 was not closed cleanly", True),
                 ("gh", 1, b"gh: Bad credentials (HTTP 401)", False),
                 ("gh", 1, b"gh: Forbidden (HTTP 403)", False),
                 ("gh", 1, b"gh: Not Found (HTTP 404)", False),
                 ("curl", 22, b"curl: (22) The requested URL returned error: 408", False),
                 ("curl", 22, b"curl: (22) The requested URL returned error: 404", False),
                 ("curl", 56, b"curl: (56) CONNECT tunnel failed, response 407", False),
                 ("git", 128, b"fatal: Authentication failed", False),
                 ("gh", 1, b"gh: unknown flag", False))
        for command, status, diagnostic, transient in cases:
            error = subprocess.CalledProcessError(status, [command], stderr=diagnostic)
            with (self.subTest(command=command, diagnostic=diagnostic),
                  patch.object(subprocess, "check_output", side_effect=[error, b"complete"]) as calls,
                  patch("time.sleep"), redirect_stderr(io.StringIO())):
                if transient:
                    self.assertEqual(retry_read(command), b"complete")
                else:
                    with self.assertRaises(subprocess.CalledProcessError):
                        retry_read(command)
                self.assertEqual(calls.call_count, 2 if transient else 1)

    def test_notarization_wait_attempts_and_backoff_share_one_deadline(self):
        retry_read = runpy.run_path(str(RETRY))["retry_read"]
        elapsed = 0
        budgets = []

        def advance(seconds):
            nonlocal elapsed
            elapsed += seconds

        def wait(argv, *, timeout, stderr):
            budgets.append(timeout)
            if len(budgets) == 1:
                advance(100)
                raise subprocess.CalledProcessError(1, argv, stderr=b"connection reset")
            advance(timeout)
            raise subprocess.TimeoutExpired(argv, timeout)

        with (patch.object(subprocess, "check_output", side_effect=wait), patch("time.sleep", side_effect=advance),
              patch("time.monotonic", side_effect=lambda: elapsed), redirect_stderr(io.StringIO()),
              self.assertRaises(subprocess.TimeoutExpired)):
            retry_read("xcrun", "notarytool", "wait", deadline=300)
        self.assertEqual(budgets, [300, 198])
        self.assertEqual(elapsed, 300)

    def prepare_publish(self):
        scripts = self.root / "Scripts"
        scripts.mkdir()
        for name in ("release.sh", "release-common.sh", RETRY.name):
            shutil.copy(SCRIPT.with_name(name), scripts / name)
        out = self.root / "dist/v1.0.0/fixture-head"
        release_assets(out, "1.0.0", 2, "fixture-head")
        disk = self.root / "disk"
        resources = disk / "Pacemark.app/Contents/Resources"
        resources.mkdir(parents=True)
        (disk / "Applications").symlink_to("/Applications")
        for legal in ("LICENSE", "NOTICE"):
            (self.root / legal).write_text(f"Fixture {legal}\n")
            shutil.copyfile(self.root / legal, disk / legal)
            shutil.copyfile(self.root / legal, resources / legal)
        self.shim("hdiutil", '''
case "$1" in
    attach) cp -R "$FIXTURE/disk/." "$5" ;;
    detach) rm -rf -- "$2/Applications" "$2/Pacemark.app" "$2/LICENSE" "$2/NOTICE" ;;
    *) exit 97 ;;
esac
''')
        self.shim("plutil", '''
case "$2" in
    SUFeedURL) echo https://kezaer.github.io/pacemark/appcast.xml ;;
    SUPublicEDKey) echo CgeUbW5ihDn1NxWqJ1TW4lGPhb7lg5uuyEquG+bD8AA= ;;
    CFBundleIdentifier) echo com.kezaer.pacemark ;;
    CFBundleShortVersionString) echo 1.0.0 ;;
    CFBundleVersion) echo 2 ;;
    PacemarkSourceRevision) echo fixture-head ;;
    LSMinimumSystemVersion) echo 15.0 ;;
    *) exit 1 ;;
esac
''')
        self.shim("spctl", 'echo "source=Notarized Developer ID"\n')
        for tool in ("xcrun", "codesign"):
            self.shim(tool, "exit 0\n")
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
        self.shim("curl", '''
printf 'call\n' >> "$FIXTURE/curl.calls"
printf 404
echo 'curl: (22) The requested URL returned error: 404' >&2
exit 22
''')
        self.shim("python3", '''
[[ ${2:-} != Scripts/qa/live-smoke.py ]] || exit 0
exec "$FIXTURE_PYTHON" "$@"
''')
        return out

    def publish_fixture(self):
        return subprocess.run(["/bin/bash", str(self.root / "Scripts/release.sh"), "publish", "v1.0.0"],
                              cwd=self.root, capture_output=True, text=True, env={
                                  **self.shim_environment(), "FIXTURE_PYTHON": sys.executable,
                                  "PACEMARK_RELEASE_LOCKED": str(self.root),
                                  "PACEMARK_PROMOTE_VERIFIED_LOCALLY": "0",
                                  "OPENSSL": str(self.root / "bin/openssl"),
                              })

    def test_publish_attempts_a_failed_release_create_once(self):
        self.prepare_publish()
        self.shim("gh", '''
printf '%s\n' "$*" >> "$FIXTURE/gh.calls"
case "$1 $2" in
    'api repos/kezaer/pacemark/releases?per_page=100') echo '[[]]' ;;
    'release create') exit 35 ;;
    *) exit 97 ;;
esac
''')
        result = self.publish_fixture()
        self.assertEqual(result.returncode, 35, result.stderr)
        calls = (self.root / "gh.calls").read_text().splitlines()
        self.assertEqual(len(calls), 2)
        self.assertTrue(calls[0].startswith("api "))
        self.assertTrue(calls[1].startswith("release create "))
        self.assertEqual((self.root / "curl.calls").read_text(), "call\n")

    def test_publish_rechecks_the_entire_draft_before_making_it_public(self):
        out = self.prepare_publish()
        manifest = {"tag_name": "v1.0.0", "draft": True, "assets": [
            {"name": file.name, "state": "uploaded", "size": file.stat().st_size} for file in out.iterdir()
        ]}
        (self.root / "draft.json").write_text(json.dumps([[manifest]]))
        self.shim("gh", '''
case "$1 $2" in
    'api repos/kezaer/pacemark/releases?per_page=100')
        if [[ -f "$FIXTURE/read-once" ]]; then cat "$FIXTURE/final.json"
        else touch "$FIXTURE/read-once"; cat "$FIXTURE/draft.json"; fi ;;
    'release download') cp "$FIXTURE/dist/v1.0.0/fixture-head/$7" "$9/$7" ;;
    'release edit') touch "$FIXTURE/published" ;;
    *) exit 97 ;;
esac
''')
        for extra in (True, False):
            with self.subTest(extra=extra):
                assets = manifest["assets"] + ([{"name": "old-installer.zip", "state": "uploaded"}] if extra else [])
                (self.root / "final.json").write_text(json.dumps([[{**manifest, "assets": assets}]]))
                (self.root / "read-once").unlink(missing_ok=True)
                result = self.publish_fixture()
                self.assertEqual(result.returncode, int(extra), result.stdout + result.stderr)
                self.assertEqual((self.root / "published").exists(), not extra)
                if extra:
                    self.assertIn("Unexpected draft asset: old-installer.zip", result.stderr)

    def test_inline_notes_are_escaped_and_preserve_enclosure_metadata(self):
        notes, new = self.root / "notes.md", self.root / "new.xml"
        notes.write_text("## Changes\n- Fix <script>alert(1)</script>\n- Save A & B\n")
        feed(new, 23)
        revision = "a" * 40
        self.metadata("notes", new, notes, revision)
        item = ET.parse(new).find("./channel/item")
        self.assertEqual(item.findtext(PACEMARK + "sourceRevision"), revision)
        self.assertEqual(item.find("enclosure").get(NS + "edSignature"), "fixture")
        self.assertEqual(item.findtext("description"), "\n".join((
            "<h2>Changes</h2>", "<ul>", "<li>Fix &lt;script&gt;alert(1)&lt;/script&gt;</li>",
            "<li>Save A &amp; B</li>", "</ul>")))


class PackagingTests(unittest.TestCase):
    def test_recut_ignores_valid_packages_for_the_previous_commit(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            repo = root / "source"
            scripts = repo / "Scripts"
            scripts.mkdir(parents=True)

            def git(*args):
                return subprocess.check_output([real_git(), *args], cwd=repo, timeout=120, text=True).strip()

            for name in ("release.sh", "release-common.sh", RETRY.name):
                shutil.copyfile(SCRIPT.with_name(name), scripts / name)
            builder = scripts / "build-app.sh"
            builder.write_text("#!/bin/bash\necho 'fixture reached package build'\nexit 73\n")
            builder.chmod(0o755)
            git("init", "-q", "-b", "main")
            git("config", "user.name", "Fixture")
            git("config", "user.email", "fixture@example.invalid")
            git("add", "Scripts")
            git("-c", "commit.gpgsign=false", "commit", "-qm", "First cut")
            first = git("rev-parse", "HEAD")
            git("tag", "--annotate", "--no-sign", "v1.5.15", "-m", "Pacemark 1.5.15", "-m", "Build: 25")
            git("-c", "commit.gpgsign=false", "commit", "--allow-empty", "-qm", "Recut")
            revision = git("rev-parse", "HEAD")
            git("tag", "--force", "--annotate", "--no-sign", "v1.5.15", "-m", "Pacemark 1.5.15", "-m", "Build: 25")
            git("update-ref", "refs/remotes/origin/main", revision)
            remote = root / "remote.git"
            git("clone", "-q", "--bare", str(repo), str(remote))
            origin = "https://github.com/kezaer/pacemark.git"
            git("remote", "add", "origin", origin)
            git_proxy = root / "git"
            git_proxy.write_text("""#!/bin/bash
if [[ $1 == ls-remote && $2 == --refs && $3 == origin ]]; then
  exec "$FIXTURE_GIT" ls-remote --refs "$FIXTURE_REMOTE" "${@:4}"
fi
exec "$FIXTURE_GIT" "$@"
""")
            git_proxy.chmod(0o755)

            stale = repo / "dist/v1.5.15"
            name = release_assets(stale, "1.5.15", 25, first)
            appcast = stale / "appcast.xml"
            tree = ET.parse(appcast)
            item = tree.find("./channel/item")
            revision_field = item.find(PACEMARK + "sourceRevision")
            previous = stale / first
            previous.mkdir()
            for file in (stale / name, stale / f"{name}.sha256", appcast):
                shutil.copyfile(file, previous / file.name)

            openssl = root / "openssl"
            openssl.write_text("#!/bin/bash\nif [[ $1 == version ]]; then echo 'OpenSSL 3.0.0'; fi\n")
            openssl.chmod(0o755)
            env = {**os.environ, "OPENSSL": str(openssl), "GIT_ALLOW_PROTOCOL": "file",
                   "PATH": f"{root}:{os.environ['PATH']}", "FIXTURE_GIT": real_git(),
                   "FIXTURE_REMOTE": str(remote)}

            def package():
                return subprocess.run(
                    ["bash", str(scripts / "release.sh"), "package", "v1.5.15", "--build", "25"],
                    cwd=repo, env=env, capture_output=True, text=True, timeout=120,
                )

            result = package()
            self.assertEqual(result.returncode, 73, result.stdout + result.stderr)
            self.assertIn("fixture reached package build", result.stdout)

            shutil.copytree(previous, stale / revision)
            result = package()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Appcast source revision differs from the release commit", result.stderr)
            item.find(NS + "version").text = "24"
            revision_field.text = revision
            tree.write(stale / revision / "appcast.xml")
            result = package()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Appcast build differs from the expected release build", result.stderr)

    def test_codesign_retries_only_timestamp_service_failures(self):
        command = r"""
source "$1"
calls=$2
delays=$3
message=$4
failures=$5
codesign() {
  local attempts
  attempts=$(wc -l < "$calls")
  printf '%s\n' "$*" >> "$calls"
  if (( attempts < failures )); then
    printf '%s\n' "$message" >&2
    return 42
  fi
}
sleep() { printf '%s\n' "$1" >> "$delays"; }
codesign_with_timestamp --force --sign Fixture Downloader.xpc
"""
        unavailable = "codesign: The timestamp service is not available."
        for message, failures, expected_status, expected_delays in (
            (unavailable, 2, 0, ["1", "2"]),
            (unavailable, 99, 42, ["1", "2", "3"]),
            ("codesign: no identity found", 1, 42, []),
        ):
            with self.subTest(message=message, failures=failures), tempfile.TemporaryDirectory() as directory:
                calls, delays = (Path(directory) / name for name in ("calls", "delays"))
                calls.touch()
                delays.touch()
                result = subprocess.run(
                    ["bash", "-euc", command, "fixture", str(SCRIPT.with_name("release-common.sh")),
                     str(calls), str(delays), message, str(failures)],
                    capture_output=True, text=True, timeout=120,
                )
                self.assertEqual(result.returncode, expected_status, result.stderr)
                self.assertEqual(delays.read_text().splitlines(), expected_delays)
                self.assertEqual(calls.read_text().splitlines(), [
                    "--timestamp --force --sign Fixture Downloader.xpc",
                ] * (1 + len(expected_delays)))


    def test_disk_image_creation_retries_only_a_busy_resource(self):
        command = """
source "$1"
calls=$2
delays=$3
message=$4
failures=$5
hdiutil() {
  local attempts
  attempts=$(wc -l < "$calls")
  printf '%s\\n' "$*" >> "$calls"
  if (( attempts < failures )); then
    printf '%s\\n' "$message" >&2
    return 1
  fi
}
sleep() { printf '%s\\n' "$1" >> "$delays"; }
hdiutil_create_with_retry -ov -volname Pacemark -srcfolder stage new.dmg
"""
        busy = "hdiutil: create failed - Resource busy"
        for message, failures, expected_status, expected_delays in (
            (busy, 2, 0, ["5", "10"]),
            (busy, 99, 1, ["5", "10", "15"]),
            ("hdiutil: create failed - No space left on device", 1, 1, []),
        ):
            with self.subTest(message=message, failures=failures), tempfile.TemporaryDirectory() as directory:
                calls, delays = (Path(directory) / name for name in ("calls", "delays"))
                calls.touch()
                delays.touch()
                result = subprocess.run(
                    ["bash", "-euc", command, "fixture", str(SCRIPT.with_name("release-common.sh")),
                     str(calls), str(delays), message, str(failures)],
                    capture_output=True, text=True, timeout=120,
                )
                self.assertEqual(result.returncode, expected_status, result.stderr)
                self.assertEqual(delays.read_text().splitlines(), expected_delays)
                self.assertEqual(calls.read_text().splitlines(), [
                    "create -ov -volname Pacemark -srcfolder stage new.dmg",
                ] * (1 + len(expected_delays)))

if __name__ == "__main__":
    unittest.main()
