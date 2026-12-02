"""Exercise the shared command used by the local publisher and hosted release workflow."""

from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

QA = Path(__file__).resolve().parent
SHA = "a" * 40
MACOS_BUILD = "26B131"


def report(now):
    examples = json.loads((QA / "live-smoke-examples.json").read_text())
    planned = {"live-alert": "live-alert", "settings-alert": "settings-alert"}
    planned.update({f"example-{index}": name for index, name in enumerate(examples)})
    item = {"x": 1110, "y": 1137, "width": 46, "height": 25}
    return {
        "version": 2, "passed": True, "appFinished": True, "sha": SHA, "errors": [],
        "macOS": "27.2.1", "macOSBuild": MACOS_BUILD, "appBuild": "7",
        "timestamp": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "expectedExamples": examples,
        "resetChips": {"owned": True, "shadow": True, "folder": True},
        "t3Logins": {"100": False, "200": True, "Local": False},
        "cliMergedInto100": True, "localAvailableAndUntracked": True,
        "expiringResetRows": ["Fixture Owned", "100 (T3 Code)"],
        "logs": {"file": "run.test/callout.log", "livePosts": 2, "startedExamples": True,
                 "orderedLivePanels": 2, "orderedExamples": len(examples)},
        "baselines": {
            name: {"screenshot": f"run.test/{name}-baseline.png", "region": [650, 0, 966, 180],
                   "observed": {"mainDisplay": 1, "item": item,
                                "screen": {"x": 0, "y": 0, "width": 1800, "height": 1169}}}
            for name in ("inactive", "settings")
        },
        "presentations": {
            key: {"passed": True, "identifier": identifier, "changedPixelFraction": 0.4,
                  "screenshot": f"run.test/{key}.png",
                  "baseline": "run.test/settings-baseline.png" if key == "settings-alert"
                  else "run.test/inactive-baseline.png",
                  "observed": {"identifier": identifier, "settingsFrontmost": key == "settings-alert",
                               "display": 1, "item": item, "caretX": 1133,
                               "anchor": {"x": 1051.5, "y": 1093, "width": 163, "height": 32},
                               "panel": {"x": 1043, "y": 1087, "width": 179, "height": 44}}}
            for key, identifier in planned.items()
        },
    }


class ReleaseEvidenceTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.path = self.root / "report.json"
        self.project = self.root / "project.yml"
        self.project.write_text("    CURRENT_PROJECT_VERSION: 7\n")
        self.now = datetime.now(timezone.utc)
        self.record = report(self.now)
        self.log = self.root / "override.log"
        self.summary = self.root / "summary.md"

    def invoke(self, mode="--verify", sha=SHA, build=MACOS_BUILD, reason=None, content=None):
        self.path.write_text(json.dumps(self.record) if content is None else content)
        args = [sys.executable, "-I", str(QA / "live-smoke.py"), mode, str(self.path), sha,
                "--project", str(self.project), "--macos-build", build]
        if mode == "--gate":
            args += ["--tag", "v1.0.0", "--override-log", str(self.log), "--summary", str(self.summary)]
        env = os.environ.copy()
        env.pop("PACEMARK_LIVE_SMOKE_OVERRIDE_REASON", None)
        if reason is not None:
            env["PACEMARK_LIVE_SMOKE_OVERRIDE_REASON"] = reason
        return subprocess.run(args, env=env, capture_output=True, text=True, check=False)

    def rejected(self, result, reason):
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(reason, result.stderr)

    def test_valid_report_and_matching_build_pass(self):
        result = self.invoke()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_other_sha_or_build_is_rejected(self):
        self.rejected(self.invoke(sha="b" * 40), "report SHA differs")
        self.rejected(self.invoke(build="26B132"), "different macOS build")
        self.project.write_text("CURRENT_PROJECT_VERSION: 8\n")
        self.rejected(self.invoke(), "different app build")

    def test_failed_stale_and_future_reports_are_rejected(self):
        self.record["passed"] = False
        self.rejected(self.invoke(), "did not pass")
        for offset in (-25, 1):
            self.record = report(self.now + timedelta(hours=offset))
            self.rejected(self.invoke(), "no more than 24 hours")

    def test_malformed_or_partial_reports_are_rejected(self):
        self.rejected(self.invoke(content="{"), "verification failed")
        self.rejected(self.invoke(content="[]"), "JSON object")
        for field, value, reason in (
            ("version", True, "unsupported report version"),
            ("errors", None, "errors must be present"),
            ("expectedExamples", self.record["expectedExamples"][:-1], "full example roster"),
            ("baselines", {}, "baselines are required"),
            ("expiringResetRows", ["Fixture Owned"], "Expiring Resets pane did not show the T3 login"),
            ("cliMergedInto100", False, "CLI must merge"),
            ("localAvailableAndUntracked", False, "Local must be available and untracked"),
            ("resetChips", {"owned": 1, "shadow": True, "folder": True}, "reset chips"),
        ):
            with self.subTest(field=field):
                self.record = report(self.now)
                self.record[field] = value
                self.rejected(self.invoke(), reason)
        self.record = report(self.now)
        self.record.pop("errors")
        self.rejected(self.invoke(), "errors must be present")
        self.record = report(self.now)
        self.record["presentations"]["live-alert"]["changedPixelFraction"] = True
        self.rejected(self.invoke(), "invalid pixel evidence")
        self.record = report(self.now)
        self.record["presentations"]["live-alert"]["observed"]["panel"]["y"] = True
        self.rejected(self.invoke(), "invalid panel geometry")

    def test_release_gate_blocks_invalid_evidence_and_audits_an_override(self):
        self.assertEqual(self.invoke("--gate").returncode, 0)
        self.assertFalse(self.log.exists())
        for reason in (None, "   ", "bad\nreason"):
            self.rejected(self.invoke("--gate", content="", reason=reason), "requires a passing report")
        self.rejected(self.invoke("--gate", sha="b" * 40), "report SHA differs")
        self.record["passed"] = False
        result = self.invoke("--gate", reason="Approved emergency release")
        self.assertEqual(result.returncode, 0, result.stderr)
        for audit in (result.stderr, self.log.read_text(), self.summary.read_text()):
            self.assertRegex(audit, r"LIVE SMOKE OVERRIDE \d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z")
            self.assertIn(f"v1.0.0 {SHA}: Approved emergency release", audit)


if __name__ == "__main__":
    unittest.main()
