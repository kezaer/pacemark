"""Check the release gate and the Enclosure Bar click contract without touching the menu bar."""
from datetime import datetime, timedelta, timezone
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

SPEC = importlib.util.spec_from_file_location("live_smoke", Path(__file__).with_name("live-smoke.py"))
smoke = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(smoke)

SHA = "a" * 40
VERSION = "2.0.1"
BUILD = "25"
MACOS = "26B131"
FRAME = {"x": 100, "y": 0, "width": 40, "height": 25}


class ReleaseGate(unittest.TestCase):
    def test_only_fresh_complete_evidence_for_this_build_passes(self):
        now = datetime(2026, 12, 11, 2, tzinfo=timezone.utc)
        dated = lambda date: date.strftime("%Y-%m-%dT%H:%M:%SZ")
        evidence = {"schema": 3, "sha": SHA, "version": VERSION, "build": BUILD, "macOSBuild": MACOS,
                    "timestamp": dated(now), "passed": True, "errors": [], "launched": True,
                    "item": FRAME, "opened": True, "closed": True,
                    "sessionEnd": {"active": False, "unrestored": []}}
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "report.json"
            path.write_text(json.dumps(evidence))
            smoke.verify(path, SHA, VERSION, BUILD, MACOS, now)
            for change in ({"schema": 2}, {"sha": "b" * 40}, {"version": "2.0.0"}, {"build": "26"},
                           {"macOSBuild": "26B132"}, {"timestamp": dated(now - timedelta(hours=25))},
                           {"timestamp": dated(now + timedelta(seconds=1))}, {"passed": False},
                           {"errors": ["Click unavailable"]}, {"launched": False},
                           {"item": {**FRAME, "width": 0}}, {"opened": False}, {"closed": False},
                           {"sessionEnd": {"active": False, "unrestored": ["fixture"]}}):
                with self.subTest(change=change):
                    path.write_text(json.dumps({**evidence, **change}))
                    with self.assertRaises(ValueError):
                        smoke.verify(path, SHA, VERSION, BUILD, MACOS, now)

            evidence.pop("opened")
            evidence.pop("closed")
            evidence["clickSkipped"] = smoke.CLICK_SKIP
            path.write_text(json.dumps(evidence))
            smoke.verify(path, SHA, VERSION, BUILD, MACOS, now)
            for change in ({"item": None}, {"launched": False}, {"closed": False}, {"clickSkipped": "manual skip"}):
                with self.subTest(skipped=change):
                    path.write_text(json.dumps({**evidence, **change}))
                    with self.assertRaises(ValueError):
                        smoke.verify(path, SHA, VERSION, BUILD, MACOS, now)


class EnclosureBarTest(unittest.TestCase):
    def smoke(self, click_available):
        calls = []
        commands = [{"name": "end_test_session", "inputSchema": {"properties": {"session_id": {}}}}]
        if click_available:
            commands.append({"name": "click_item", "inputSchema": {"properties": {"bundle_id": {}}}})
        replies = {"status": {"permissions": {"accessibility": True}}, "--help": {"commands": commands},
                   "test-begin": {"session_id": "owned", "unapplied": []}, "wait_for_item": {"frame": FRAME},
                   "click_item": {}, "test-end": {"active": False, "unrestored": []}}

        def bar(command_path, command, *args, **kwargs):
            calls.append((command, *args))
            return replies[command]

        process = Mock()
        process.poll.return_value = None
        evidence = {}
        with tempfile.TemporaryDirectory() as directory, patch.object(smoke, "bar_cli", return_value="bar"), \
                patch.object(smoke, "ctl", side_effect=bar), patch.object(smoke, "wait_event") as wait, \
                patch.object(smoke.subprocess, "Popen", return_value=process):
            stage = Path(directory)
            smoke.run(stage, stage, stage, evidence)
            self.assertEqual([call.args[1] for call in wait.call_args_list],
                             ["ready", "opened", "closed"] if click_available else ["ready"])
            smoke.check_evidence({"errors": [], **evidence})
            if not click_available:
                self.assertEqual(evidence["clickSkipped"], smoke.CLICK_SKIP)
        clicks = [call for call in calls if call[0] == "click_item"]
        self.assertEqual(clicks, [("click_item", "--bundle-id", smoke.BUNDLE)] * (2 if click_available else 0))
        self.assertEqual(calls[-1], ("test-end", "--session-id", "owned"))
        process.terminate.assert_called_once()

    def test_clicks_via_enclosure_bar_and_waits_for_open_and_close(self):
        self.smoke(True)

    def test_missing_click_skips_the_popover_and_still_requires_launch_and_item(self):
        self.smoke(False)


if __name__ == "__main__":
    unittest.main()
