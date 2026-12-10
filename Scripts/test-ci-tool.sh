#!/bin/bash
# Self-test for Scripts/ci.sh: job names, recipes, argument handling and the dry run.
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$scripts")
cd "$root"
PYTHONDONTWRITEBYTECODE=1 python3 -B - "$scripts" <<'PY'
import json, os, sys, unittest
sys.path.insert(0, sys.argv[1])
import ci_tool as ci

ROOT = os.path.dirname(sys.argv[1])
WORKFLOW = open(os.path.join(ROOT, ".github/workflows/ci.yml")).read()
RECIPES = json.load(open(os.path.join(ROOT, ".xiabo/recipes.json")))
JOBS = ci.parse_jobs(WORKFLOW)


class JobMapping(unittest.TestCase):
    def test_hosted_names_are_the_status_contexts(self):
        self.assertEqual(dict(JOBS), {
            "swift-package": "swift build + swift test",
            "mac-app-tests": "Mac app tests",
            "qa-display-smoke": "QA display and rendered layout",
        })

    def test_every_job_has_one_recipe_that_replays_it(self):
        self.assertEqual(ci.check_recipes(JOBS, RECIPES), [])

    def test_recipe_drift_is_reported(self):
        self.assertIn("no recipe for job mac-app-tests", ci.check_recipes(JOBS, {k: v for k, v in RECIPES.items() if k != "mac-app-tests"}))
        self.assertIn("recipe extra has no job in ci.yml (name non-CI recipes dev-*)", ci.check_recipes(JOBS, {**RECIPES, "extra": {}}))
        self.assertTrue(ci.check_recipes(JOBS, {**RECIPES, "swift-package": {"command": ["true"], "requires": ["os=macos"]}}))

    def test_job_selection(self):
        keys = [k for k, _ in JOBS]
        self.assertEqual(ci.resolve_jobs(JOBS, None), keys)
        self.assertEqual(ci.resolve_jobs(JOBS, ["Mac app tests"]), ["mac-app-tests"])
        self.assertEqual(ci.resolve_jobs(JOBS, ["qa-display-smoke", "swift-package", "swift-package"]), ["swift-package", "qa-display-smoke"])
        with self.assertRaises(ci.CIError):
            ci.resolve_jobs(JOBS, ["nope"])

    def test_only_the_graphical_jobs_are_pinned(self):
        pins = {k: (v.get("ci") or {}).get("pin") for k, v in RECIPES.items() if k in dict(JOBS)}
        self.assertEqual(pins, {"swift-package": None, "mac-app-tests": "local", "qa-display-smoke": "local"})
        argv = ci.xiabo_submit_argv("/r", "abc", "qa-display-smoke", RECIPES["qa-display-smoke"])
        self.assertEqual(argv[argv.index("--worker") + 1], "local")
        self.assertNotIn("--worker", ci.xiabo_submit_argv("/r", "abc", "swift-package", RECIPES["swift-package"]))
        self.assertEqual(ci.xiabo_submit_argv("/r", "abc", "mac-app-tests", RECIPES["mac-app-tests"], "air32")[-2:], ["--worker", "air32"])


class Statuses(unittest.TestCase):
    def test_description_round_trips(self):
        text = ci.describe_status("success", job_id=12, runner="air32", tested="1" * 40, base="2" * 40, seconds=754)
        self.assertLessEqual(len(text), 140)
        self.assertEqual(ci.parse_status_description(text), {"job": 12, "runner": "air32", "merge": "1111111", "base": "2222222", "rev": None})
        rev = ci.describe_status("failure", job_id=3, runner="local", tested="a" * 40, base=None)
        self.assertEqual(ci.parse_status_description(rev)["rev"], "aaaaaaa")
        self.assertIsNone(ci.parse_status_description("Build succeeded"))

    def test_live_qa_that_could_not_run_is_named_in_the_status(self):
        log = "x\nlive QA could not run: Ledger rhythm geometry: Accessibility permission required for python3.14 (/Users/me/Library/Application Support/Xiabo/Runner/python/bin/python3.14)\n"
        note = ci.live_qa_note(log)
        self.assertEqual(note, "live QA could not run: Accessibility permission required for python3.14 (/Users/me/Library/Application Support/Xiabo/Runner/python/bin/python3.14)")
        text = ci.describe_status("failure", job_id=32, runner="local", tested="1" * 40, base="2" * 40, seconds=754, note=note)
        self.assertLessEqual(len(text), 140)
        self.assertIn("failed: live QA could not run", text)
        self.assertEqual(ci.parse_status_description(text), {"job": 32, "runner": "local", "merge": "1111111", "base": "2222222", "rev": None})
        self.assertTrue(text.endswith("12m34s"))
        self.assertEqual(ci.live_qa_note("**live QA could not run: Ledger rhythm geometry: Screen Recording permission required for x**\n"),
                         "live QA could not run: Screen Recording permission required for x")
        self.assertIsNone(ci.live_qa_note("ordinary failure\n"))
        self.assertIn("failed", ci.describe_status("failure", job_id=1, runner="local", tested="1" * 40, base=None))
        self.assertNotIn("live QA", ci.describe_status("success", job_id=1, runner="local", tested="1" * 40, base=None, note=note))

    def test_xiabo_states(self):
        self.assertEqual([ci.state_for(s) for s in ("passed", "failed", "unresolved", "withdrawn")], ["success", "failure", "error", "error"])

    def reports(self, statuses, runs):
        return ci.latest_reports(["Mac app tests"], statuses, runs)

    def test_newest_source_wins_and_base_must_be_current(self):
        base, date = "b" * 40, ci.parse_time("2026-12-09T10:00:00Z")
        local = {"context": "Mac app tests", "state": "success", "updated_at": "2026-12-09T11:00:00Z",
                 "description": ci.describe_status("success", job_id=1, runner="local", tested="m" * 40, base=base)}
        hosted = {"name": "Mac app tests", "status": "completed", "conclusion": "failure", "started_at": "2026-12-09T09:00:00Z", "completed_at": "2026-12-09T09:30:00Z"}
        rows, problems = ci.assess(self.reports([local], [hosted]), base, date)
        self.assertEqual((rows[0][1], problems), ("xiabo", []))
        _, problems = ci.assess(self.reports([local], [hosted]), "c" * 40, date)
        self.assertEqual(problems, ["Mac app tests: result does not contain the current base"])
        newer = dict(hosted, started_at="2026-12-09T12:00:00Z", completed_at="2026-12-09T12:10:00Z")
        rows, problems = ci.assess(self.reports([local], [newer]), base, date)
        self.assertEqual(rows[0][1], "github")
        self.assertEqual(problems, ["Mac app tests: latest report is failure (github)"])
        self.assertEqual(ci.assess(self.reports([], []), base, date)[1], ["Mac app tests: no report for this head"])


class AdHoc(unittest.TestCase):
    def test_dev_recipes_are_valid_and_not_ci_jobs(self):
        dev = [k for k in RECIPES if k.startswith("dev-")]
        self.assertEqual(sorted(dev), ["dev-ledger-rhythm", "dev-mac-app-tests", "dev-swift-test", "dev-ui-pass"])
        for key in dev:
            self.assertEqual(RECIPES[key]["command"][0], "Scripts/dev-run.sh")
        self.assertEqual({k: (RECIPES[k].get("ci") or {}).get("pin") for k in dev},
                         {"dev-swift-test": None, "dev-mac-app-tests": "local", "dev-ui-pass": "local", "dev-ledger-rhythm": "local"})
        self.assertIn("recipe stray has no job in ci.yml (name non-CI recipes dev-*)", ci.check_recipes(JOBS, {**RECIPES, "stray": {"command": ["x"], "requires": ["os=macos"]}}))

    def test_adhoc_command_form(self):
        argv = ci.xiabo_adhoc_argv("/r", "abc", ["Scripts/dev-run.sh", "ui-pass", "--pace-states"], pin_local=True)
        self.assertEqual(argv[argv.index("--"):], ["--", "Scripts/dev-run.sh", "ui-pass", "--pace-states"])
        self.assertEqual(argv[argv.index("--worker") + 1], "local")
        self.assertEqual([argv[i + 1] for i, a in enumerate(argv) if a == "--requires"], ["os=macos", "xcode=27"])
        self.assertNotIn("--worker", ci.xiabo_adhoc_argv("/r", "abc", ["true"], pin_local=False))


class HostedCleanup(unittest.TestCase):
    """Deleting cancelled hosted runs: only ours, only first attempts, never a real result."""

    RUN = {"status": "completed", "conclusion": "cancelled", "run_attempt": 1}

    def setUp(self):
        import tempfile
        from unittest import mock
        self.tmp = tempfile.TemporaryDirectory()
        self.ledger = os.path.join(self.tmp.name, "pacemark-ci", "cancelled.json")
        self.patch = mock.patch.object(ci, "cancel_ledger_path", lambda: self.ledger)
        self.patch.start()

    def tearDown(self):
        self.patch.stop()
        self.tmp.cleanup()

    def test_helper_name_matches_the_workflow(self):
        import subprocess
        script = 'require "yaml"; puts YAML.load(STDIN.read).fetch("jobs").fetch("changes").fetch("name")'
        name = subprocess.run(["ruby", "-e", script], input=WORKFLOW, text=True, capture_output=True, check=True).stdout.strip()
        self.assertEqual(name, ci.HELPER_NAME)

    def test_only_a_cancelled_first_attempt_without_results_is_disposable(self):
        cancelled = [{"name": "Mac app tests", "conclusion": "cancelled"}, {"name": "QA display and rendered layout", "conclusion": "skipped"}]
        helper_ok = {"name": "Changed paths", "conclusion": "success"}
        self.assertTrue(ci.disposable_cancelled_run(self.RUN, cancelled + [helper_ok], 1))
        self.assertTrue(ci.disposable_cancelled_run(self.RUN, [{"name": "x", "conclusion": None}], 1))
        self.assertFalse(ci.disposable_cancelled_run(dict(self.RUN, run_attempt=2), cancelled, 2), "a rerun hides attempt 1")
        self.assertFalse(ci.disposable_cancelled_run(dict(self.RUN, run_attempt=2), cancelled, 1), "rerun since we cancelled")
        self.assertFalse(ci.disposable_cancelled_run(dict(self.RUN, conclusion="failure"), cancelled, 1))
        self.assertFalse(ci.disposable_cancelled_run(dict(self.RUN, status="in_progress", conclusion=None), cancelled, 1))
        self.assertFalse(ci.disposable_cancelled_run(self.RUN, cancelled + [{"name": "Changed paths", "conclusion": "failure"}], 1))
        self.assertFalse(ci.disposable_cancelled_run(self.RUN, cancelled + [{"name": "swift build + swift test", "conclusion": "success"}], 1))
        self.assertFalse(ci.disposable_cancelled_run(self.RUN, cancelled + [{"name": "Mac app tests", "conclusion": "failure"}], 1))

    def clear(self, runs, delete_results):
        from unittest import mock
        calls = []

        def api(path, *extra):
            ident = int(path.split("/runs/")[1].split("/")[0].split("?")[0])
            if path.endswith(str(ident)):
                return runs[ident]
            return {"jobs": [{"name": "Mac app tests", "conclusion": "cancelled"}]}

        def run(argv, **kwargs):
            calls.append(argv)
            code, err = delete_results.pop(0)
            return mock.Mock(returncode=code, stdout="", stderr=err)

        with mock.patch.object(ci, "api", api), mock.patch.object(ci, "run", run), \
                mock.patch.object(ci.time, "sleep", lambda _: None), mock.patch.object(ci, "say", lambda *_: None):
            deleted = ci.clear_cancelled_hosted("o/r", [(ident, 1) for ident in runs], wait=0)
        return deleted, calls

    def test_deletes_only_the_runs_it_was_given_and_counts_real_deletions(self):
        deleted, calls = self.clear({11: self.RUN, 12: dict(self.RUN, conclusion="success")}, [(0, "")])
        self.assertEqual(deleted, 1)
        self.assertEqual([c[-1] for c in calls], ["repos/o/r/actions/runs/11"])

    def test_a_refused_or_missing_delete_is_not_counted(self):
        deleted, calls = self.clear({21: self.RUN, 22: self.RUN}, [(1, "HTTP 404: Not Found"), (1, "HTTP 403: Forbidden")])
        self.assertEqual((deleted, len(calls)), (0, 2))

    def local(self, job, ui, pr=7, wait=None):
        """command_local with Xiabo and GitHub stubbed; returns the order of hosted and status calls."""
        from unittest import mock
        import types
        events = []
        self.cleared = []
        args = types.SimpleNamespace(pr=pr, rev=None if pr else "abc", job=job, dry_run=False, worker=None, timeout=60, repo_slug="o/r")
        wait = wait or (lambda ids, t: {i: {"state": "passed"} for i in ids})
        submitted = iter(range(100, 110))
        patches = [
            mock.patch.object(ci, "git", lambda *a, **k: "/r"),
            mock.patch.object(ci, "resolve_target", lambda *a: ("h" * 40, "m" * 40, "b" * 40, "PR #7")),
            mock.patch.object(ci, "load_definitions", lambda *a: (JOBS, RECIPES)),
            mock.patch.object(ci, "ui_gated_jobs", lambda *a: {"qa-display-smoke"}),
            mock.patch.object(ci, "ui_changed", lambda *a: ui),
            mock.patch.object(ci.shutil, "which", lambda *a: "/bin/xiabo"),
            mock.patch.object(ci, "run", lambda argv, **k: mock.Mock(stdout=json.dumps({"id": next(submitted)}))),
            mock.patch.object(ci, "wait_for_jobs", wait),
            mock.patch.object(ci, "summarize_job", lambda *a: ("success", "local", 1, None)),
            mock.patch.object(ci, "cancel_hosted", lambda *a, **k: events.append("cancel") or [(5, 1)]),
            mock.patch.object(ci, "owned_cancelled_runs", lambda *a: [(5, 1), (9, 1)]),
            mock.patch.object(ci, "clear_cancelled_hosted", lambda slug, runs, **k: events.append("clear") or self.cleared.append(runs) or 1),
            mock.patch.object(ci, "post_status", lambda slug, sha, ctx, state, *a, **k: events.append(f"{state}:{ctx}")),
            mock.patch.object(ci, "api", lambda path: {"base": {"ref": "main"}} if "/pulls/" in path else {"commit": {"sha": "b" * 40}}),
            mock.patch.object(ci, "say", lambda *a: None),
        ]
        for item in patches:
            item.start()
        try:
            self.assertEqual(ci.command_local(args), 0)
        finally:
            for item in patches:
                item.stop()
        return events

    def test_a_partial_run_never_cancels_or_deletes_hosted_runs(self):
        events = self.local(["qa-display-smoke"], ui=False)
        self.assertNotIn("cancel", events)
        self.assertNotIn("clear", events)
        self.assertEqual(events, ["success:QA display and rendered layout"])

    def test_a_full_run_cancels_only_after_every_job_passed_then_posts(self):
        events = self.local(None, ui=True)
        self.assertEqual(events[:3], ["pending:swift build + swift test", "pending:Mac app tests", "pending:QA display and rendered layout"])
        self.assertEqual(events[3:], ["cancel", "clear", "success:swift build + swift test", "success:Mac app tests",
                                      "success:QA display and rendered layout"])

    def test_a_full_run_also_clears_runs_an_earlier_run_left_cancelled(self):
        self.local(None, ui=True)
        self.assertEqual(self.cleared, [[(5, 1), (9, 1)]])

    def test_owned_cancelled_runs_are_recorded_settled_first_attempts_of_this_pr(self):
        from unittest import mock
        mine = {"event": "pull_request", "run_attempt": 1, "status": "completed", "conclusion": "cancelled", "pull_requests": [{"number": 7}]}
        runs = [dict(mine, id=1), dict(mine, id=2, run_attempt=2), dict(mine, id=3, conclusion="failure"),
                dict(mine, id=4, status="in_progress"), dict(mine, id=5, event="push"), dict(mine, id=6, pull_requests=[{"number": 8}]),
                dict(mine, id=7, pull_requests=[]), dict(mine, id=8)]
        for ident in range(1, 8):  # run 8 was cancelled by hand: same shape, never recorded
            ci.record_cancel("o/r", 7, "h" * 40, ident, 1)
        ci.record_cancel("o/r", 7, "x" * 40, 8, 1)  # recorded for another head
        with mock.patch.object(ci, "pr_hosted_runs", lambda *a: runs):
            self.assertEqual(ci.owned_cancelled_runs("o/r", "h" * 40, 7), [(1, 1)])

    def test_a_recorded_cancel_is_cleaned_up_on_retry_and_leaves_the_record(self):
        from unittest import mock
        ci.record_cancel("o/r", 7, "h" * 40, 31, 1)
        runs = [dict(self.RUN, id=31, event="pull_request", pull_requests=[{"number": 7}]),
                dict(self.RUN, id=32, event="pull_request", pull_requests=[{"number": 7}])]
        with mock.patch.object(ci, "pr_hosted_runs", lambda *a: runs):
            owned = ci.owned_cancelled_runs("o/r", "h" * 40, 7)
        self.assertEqual(owned, [(31, 1)])
        deleted, calls = self.clear({31: self.RUN}, [(0, "")])
        self.assertEqual((deleted, [c[-1] for c in calls]), (1, ["repos/o/r/actions/runs/31"]))
        self.assertEqual(ci.read_cancel_ledger(), [])

    def test_a_run_mixed_by_a_job_finishing_mid_cancel_gets_a_rerun_hint(self):
        from unittest import mock
        said = []
        run_ = {"status": "completed", "conclusion": "cancelled", "run_attempt": 1}
        jobs = [{"name": "swift build + swift test", "conclusion": "success"}, {"name": "Mac app tests", "conclusion": "cancelled"}]
        ci.record_cancel("o/r", 7, "h" * 40, 42, 1)
        listed = [dict(run_, id=42, event="pull_request", pull_requests=[{"number": 7}])]
        with mock.patch.object(ci, "api", lambda path: {"jobs": jobs} if "/jobs" in path else run_), \
                mock.patch.object(ci, "pr_hosted_runs", lambda *a: listed), \
                mock.patch.object(ci, "run", lambda *a, **k: self.fail("must not delete")), mock.patch.object(ci, "say", said.append):
            for _ in range(2):  # a retry finds the run again and reports it again
                blocking = []
                owned = ci.owned_cancelled_runs("o/r", "h" * 40, 7)
                self.assertEqual(owned, [(42, 1)])
                self.assertEqual(ci.clear_cancelled_hosted("o/r", owned, wait=0, blocking=blocking), 0)
                self.assertEqual(blocking, [42])
        self.assertTrue(any("gh run rerun 42 --failed --repo o/r" in line for line in said), said)
        self.assertEqual([e["run"] for e in ci.read_cancel_ledger()], [42])

    def test_a_run_that_settled_without_a_cancelled_check_leaves_the_ledger(self):
        from unittest import mock
        ci.record_cancel("o/r", 7, "h" * 40, 43, 1)
        ci.record_cancel("o/r", 7, "h" * 40, 44, 1)
        finished = {"status": "completed", "conclusion": "success", "run_attempt": 1}
        with mock.patch.object(ci, "api", lambda path: {"jobs": []} if "/jobs" in path else finished), \
                mock.patch.object(ci, "say", lambda *_: None):
            blocking = []
            ci.clear_cancelled_hosted("o/r", [(43, 1)], wait=0, blocking=blocking)
        self.assertEqual((blocking, [e["run"] for e in ci.read_cancel_ledger()]), ([], [44]))

    def test_a_rev_run_never_cancels(self):
        events = self.local(None, ui=True, pr=None)
        self.assertNotIn("cancel", events)
        self.assertNotIn("clear", events)

    def test_a_timeout_cancels_nothing_and_the_retry_cleans_up(self):
        def timeout(ids, t):
            raise ci.CIError("Timed out waiting for Xiabo.")
        with self.assertRaises(ci.CIError):
            self.local(None, ui=True, wait=timeout)
        events = self.local(None, ui=True)
        self.assertEqual(events[events.index("cancel"):events.index("cancel") + 2], ["cancel", "clear"])

    def test_cancel_takes_only_this_prs_first_attempts_without_results(self):
        from unittest import mock
        runs = [
            {"id": 1, "status": "in_progress", "event": "pull_request", "run_attempt": 1, "pull_requests": [{"number": 7}]},
            {"id": 2, "status": "queued", "event": "workflow_dispatch", "run_attempt": 1, "pull_requests": []},
            {"id": 3, "status": "queued", "event": "push", "run_attempt": 1, "pull_requests": [{"number": 7}]},
            {"id": 4, "status": "queued", "event": "pull_request", "run_attempt": 1, "pull_requests": [{"number": 8}]},
            {"id": 5, "status": "queued", "event": "pull_request", "run_attempt": 1, "pull_requests": []},
            {"id": 6, "status": "in_progress", "event": "pull_request", "run_attempt": 2, "pull_requests": [{"number": 7}]},
            {"id": 7, "status": "in_progress", "event": "pull_request", "run_attempt": 1, "pull_requests": [{"number": 7}]},
            {"id": 8, "status": "completed", "event": "pull_request", "run_attempt": 1, "pull_requests": [{"number": 7}]},
            {"id": 9, "status": "queued", "event": "pull_request", "run_attempt": 1, "pull_requests": [{"number": 7}]},
        ]
        jobs = {1: [{"name": "Changed paths", "conclusion": "success"}, {"name": "Mac app tests", "conclusion": None}],
                7: [{"name": "swift build + swift test", "conclusion": "success"}, {"name": "Mac app tests", "conclusion": None}]}
        cancels = []

        def api(path, *extra):
            if "/jobs" in path:
                ident = int(path.split("/runs/")[1].split("/")[0])
                if ident == 9:
                    raise ci.CIError("HTTP 502")
                return {"jobs": jobs[ident]}
            return {"workflow_runs": runs}

        def run(argv, **kwargs):
            cancels.append(argv[3])
            return mock.Mock(returncode=0, stdout="", stderr="")

        with mock.patch.object(ci, "api", api), mock.patch.object(ci, "run", run), mock.patch.object(ci, "say", lambda *_: None):
            self.assertEqual(ci.cancel_hosted("o/r", "h" * 40, 7, dry_run=False), [(1, 1)])
        self.assertEqual(cancels, ["1"])
        self.assertEqual(ci.read_cancel_ledger(), [{"repo": "o/r", "pr": 7, "head": "h" * 40, "run": 1, "attempt": 1}])


class Batch(unittest.TestCase):
    """`local --prs`: the PRs merged onto the base as one single-parent commit, in a scratch repo."""

    def setUp(self):
        import tempfile
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name
        self.git("init", "-q", "-b", "main")
        self.write("README.md", "base\n")
        self.write("Sources/App.swift", "let a = 1\n")
        self.base = self.commit("base")

    def tearDown(self):
        self.tmp.cleanup()

    def git(self, *args):
        env = {**os.environ, **ci.CI_IDENTITY}
        import subprocess
        return subprocess.run(["git", *args], cwd=self.root, env=env, text=True, capture_output=True, check=True).stdout.strip()

    def write(self, path, text):
        full = os.path.join(self.root, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w") as handle:
            handle.write(text)

    def commit(self, message):
        self.git("add", "-A")
        self.git("commit", "-q", "-m", message)
        return self.git("rev-parse", "HEAD")

    def branch(self, name, path, text):
        self.git("checkout", "-q", "-b", name, self.base)
        self.write(path, text)
        head = self.commit(name)
        self.git("checkout", "-q", "main")
        return head

    def test_heads_combine_into_one_commit_on_the_base(self):
        docs = self.branch("docs", "docs/ci.md", "doc\n")
        ui = self.branch("ui", "Sources/View.swift", "let v = 1\n")
        combined = ci.combine_heads(self.root, self.base, [(1, docs), (2, ui)])
        self.assertEqual(self.git("rev-list", "--parents", "-n", "1", combined).split()[1:], [self.base])
        changed = self.git("diff", "--name-only", f"{combined}^1", combined).split()
        self.assertEqual(sorted(changed), ["Sources/View.swift", "docs/ci.md"])
        self.assertIn("#1", self.git("log", "-1", "--format=%s", combined))
        self.assertEqual(combined, ci.combine_heads(self.root, self.base, [(1, docs), (2, ui)]), "deterministic")

    def test_a_conflict_names_the_pair(self):
        one = self.branch("one", "Sources/App.swift", "let a = 2\n")
        docs = self.branch("docs", "docs/ci.md", "doc\n")
        two = self.branch("two", "Sources/App.swift", "let a = 3\n")
        with self.assertRaisesRegex(ci.CIError, r"PR #3 conflicts with PR #1\."):
            ci.combine_heads(self.root, self.base, [(1, one), (2, docs), (3, two)])

    def test_a_conflict_with_the_base_says_so(self):
        stale = self.branch("stale", "Sources/App.swift", "let a = 4\n")
        self.write("Sources/App.swift", "let a = 5\n")
        tip = self.commit("main moves")
        with self.assertRaisesRegex(ci.CIError, r"PR #9 does not merge cleanly into the base"):
            ci.combine_heads(self.root, tip, [(9, stale)])

    def test_status_names_the_batch_and_still_parses(self):
        text = ci.describe_status("success", job_id=7, runner="local", tested="1" * 40, base="2" * 40, seconds=60, batch=[174, 175])
        self.assertTrue(text.endswith("batch #174 #175 · merge together"))
        self.assertLessEqual(len(text), 140)
        self.assertEqual(ci.parse_status_description(text)["base"], "2222222")
        self.assertEqual(ci.batch_key([176, 174, 175]), "batch-174-175-176")

    def test_a_long_batch_collapses_its_list_and_never_cuts_a_number(self):
        numbers = list(range(101, 118))
        text = ci.describe_status("success", job_id=0, runner="skipped", tested="1" * 40, base="2" * 40,
                                  batch=numbers, skipped=True)
        self.assertLessEqual(len(text), 140)
        self.assertTrue(text.endswith("batch #101…#117 (17 PRs) · merge together"), text)
        self.assertIn("skipped: no UI paths changed", text)
        self.assertEqual(ci.parse_status_description(text)["merge"], "1111111")
        for seconds in (59, 7_199):
            self.assertLessEqual(len(ci.describe_status("success", job_id=99999, runner="air32", tested="1" * 40,
                                                         base="2" * 40, seconds=seconds, batch=numbers)), 140)
        with self.assertRaises(ci.CIError):
            ci.describe_status("success", job_id=0, runner="r" * 120, tested="1" * 40, base="2" * 40, batch=[1])

    def test_the_combined_commit_names_its_base_for_the_ui_gate(self):
        docs = self.branch("docs", "docs/ci.md", "doc\n")
        combined = ci.combine_heads(self.root, self.base, [(1, docs)])
        trailer = self.git("log", "-1", "--format=%(trailers:key=Pacemark-CI-Base,valueonly)", combined).strip()
        self.assertEqual(trailer, self.base)

    def test_the_ui_gate_gets_the_batch_base(self):
        from unittest import mock
        seen = []
        with mock.patch.object(ci, "run", lambda argv, **k: seen.append(argv) or mock.Mock(stdout="false\n")):
            self.assertFalse(ci.ui_changed("/r", "m" * 40, "b" * 40))
            ci.ui_changed("/r", "m" * 40)
        self.assertEqual(seen[0][-4:], ["--rev", "m" * 40, "--base", "b" * 40])
        self.assertNotIn("--base", seen[1])

    def run_batch(self, job, outcome, prs=None, prs_after_cleanup=None, owned=None, clear=None, quiet=True):
        """command_local_batch with Xiabo and GitHub stubbed; returns (exit code, hosted and status calls).

        `prs` overrides what GitHub reports for a PR once the batch passed; `prs_after_cleanup`
        what it reports once the hosted cleanup ran."""
        from unittest import mock
        import types
        events = []
        args = types.SimpleNamespace(prs=[1, 2], job=job, dry_run=False, worker=None, timeout=60, repo_slug="o/r")
        submitted = iter(range(100, 110))
        heads = [(1, "a" * 40), (2, "c" * 40)]
        reported = {1: {"state": "open", "head": {"sha": "a" * 40}, "base": {"ref": "main"}, "auto_merge": None},
                    2: {"state": "open", "head": {"sha": "c" * 40}, "base": {"ref": "main"}, "auto_merge": None}}
        reported.update(prs or {})

        def api(path):
            if "/pulls/" in path:
                number = int(path.rsplit("/", 1)[1])
                if "clear" in events and prs_after_cleanup and number in prs_after_cleanup:
                    return prs_after_cleanup[number]
                return reported[number]
            return {"commit": {"sha": "b" * 40}}

        def run(argv, **k):
            return mock.Mock(stdout=json.dumps({"id": next(submitted)}))

        patches = [
            mock.patch.object(ci, "git", lambda *a, **k: "/r"),
            mock.patch.object(ci, "fetch_batch", lambda *a: (heads, "main", "b" * 40, "m" * 40)),
            mock.patch.object(ci, "load_definitions", lambda *a: (JOBS, RECIPES)),
            mock.patch.object(ci, "ui_gated_jobs", lambda *a: {"qa-display-smoke"}),
            mock.patch.object(ci, "ui_changed", lambda *a: True),
            mock.patch.object(ci.shutil, "which", lambda *a: "/bin/xiabo"),
            mock.patch.object(ci, "run", run),
            mock.patch.object(ci, "wait_for_jobs", lambda ids, t: {i: {"state": "passed"} for i in ids}),
            mock.patch.object(ci, "summarize_job", lambda *a: (outcome, "local", 1, None)),
            mock.patch.object(ci, "cancel_hosted", lambda slug, head, number, **k: events.append(f"cancel:{head[0]}") or [(5, 1)]),
            mock.patch.object(ci, "owned_cancelled_runs", owned or (lambda *a: [])),
            mock.patch.object(ci, "clear_cancelled_hosted", clear or (lambda *a, **k: events.append("clear") or 1)),
            mock.patch.object(ci, "post_status", lambda slug, sha, ctx, state, *a, **k: events.append(f"{state}:{sha[0]}:{ctx}")),
            mock.patch.object(ci, "api", api),
            mock.patch.object(ci.time, "sleep", lambda _: None),
        ] + ([mock.patch.object(ci, "say", lambda *a: None)] if quiet else [])
        for item in patches:
            item.start()
        try:
            return ci.command_local(args), events
        finally:
            for item in patches:
                item.stop()

    def test_a_passing_batch_posts_on_every_head_after_all_cleanup(self):
        code, events = self.run_batch(None, "success")
        self.assertEqual(code, 0)
        self.assertEqual(events[:4], ["cancel:a", "clear", "cancel:c", "clear"])
        jobs = ["swift build + swift test", "Mac app tests", "QA display and rendered layout"]
        self.assertEqual(events[4:], [f"success:{h}:{job}" for h in "ac" for job in jobs])

    def test_a_failing_batch_posts_nothing_and_a_partial_one_leaves_hosted_runs(self):
        self.assertEqual(self.run_batch(None, "failure"), (1, []))
        code, events = self.run_batch(["Mac app tests"], "success")
        self.assertEqual((code, events), (0, ["success:a:Mac app tests", "success:c:Mac app tests"]))

    def test_nothing_is_posted_or_cancelled_when_a_head_or_the_base_moved(self):
        moved = {"state": "open", "head": {"sha": "d" * 40}, "base": {"ref": "main"}, "auto_merge": None}
        self.assertEqual(self.run_batch(None, "success", prs={2: moved}), (1, []))
        self.assertEqual(self.run_batch(None, "success", prs={1: dict(moved, state="closed")}), (1, []))

    def test_auto_merge_on_any_pr_posts_nothing(self):
        auto = {"state": "open", "head": {"sha": "c" * 40}, "base": {"ref": "main"}, "auto_merge": {"merge_method": "merge"}}
        self.assertEqual(self.run_batch(None, "success", prs={2: auto}), (1, []))

    def test_a_failed_lookup_of_earlier_cancels_still_clears_what_was_cancelled(self):
        cleared = []

        def owned(*a):
            raise ci.CIError("HTTP 502")

        said = []
        from unittest import mock
        with mock.patch.object(ci, "say", lambda text="": said.append(text)):
            code, events = self.run_batch(None, "success", owned=owned, clear=lambda slug, runs, **k: cleared.append(runs) or 1,
                                          quiet=False)
        self.assertEqual((code, cleared), (1, [[(5, 1)], [(5, 1)]]))
        self.assertTrue(any("unable to verify earlier cancelled runs for #1" in line for line in said), said)
        self.assertFalse(any(line.startswith("\nPASSED") for line in said))

    def test_a_cancelled_check_left_after_cleanup_fails_the_batch(self):
        def clear(slug, runs, blocking=None, **k):
            blocking.append(runs[0][0])
            return 0

        code, events = self.run_batch(None, "success", clear=clear)
        self.assertEqual(code, 1)
        self.assertEqual(len([e for e in events if e.startswith("success")]), 6, "statuses still posted")

    def test_a_change_during_the_hosted_cleanup_posts_nothing(self):
        moved = {"state": "open", "head": {"sha": "d" * 40}, "base": {"ref": "main"}, "auto_merge": None}
        code, events = self.run_batch(None, "success", prs_after_cleanup={1: moved})
        self.assertEqual(code, 1)
        self.assertIn("clear", events)
        self.assertFalse([e for e in events if e.startswith("success")], events)


class Arguments(unittest.TestCase):
    def parse(self, *argv):
        return ci.build_parser().parse_args(argv)

    def test_targets(self):
        self.assertEqual(self.parse("local", "--pr", "7", "--job", "Mac app tests").pr, 7)
        self.assertEqual(self.parse("local", "--rev", "abc").rev, "abc")
        self.assertEqual(self.parse("local", "--prs", "174", "175", "--job", "QA display and rendered layout").prs, [174, 175])
        for bad in (("local",), ("local", "--pr", "1", "--rev", "x"), ("local", "--pr", "1", "--prs", "2"),
                    ("local", "--prs"), ("status", "--prs", "1"), ("status",), ("nope", "--pr", "1")):
            with self.assertRaises(SystemExit), open(os.devnull, "w") as sink:
                import contextlib
                with contextlib.redirect_stderr(sink):
                    self.parse(*bad)


unittest.main(argv=["ci-tool"], verbosity=1, exit=True)
PY

# The dry run needs no network, xiabo or credentials.
if git rev-parse --verify HEAD >/dev/null 2>&1 && git cat-file -e "HEAD:.xiabo/recipes.json" 2>/dev/null; then
    out=$("$scripts/ci.sh" local --rev HEAD --dry-run --repo-slug example/pacemark)
    grep -F "would run: xiabo submit" <<<"$out" >/dev/null
    [[ $(grep -c "would run: xiabo submit" <<<"$out") == 3 ]]
    [[ $(grep -c -- "--recipe qa-display-smoke --worker local" <<<"$out") == 1 ]]
    [[ $(grep -c -- "--recipe mac-app-tests --worker local" <<<"$out") == 1 ]]
    [[ $(grep -c "would post status success" <<<"$out") == 3 ]]
    grep -F "[swift build + swift test]" <<<"$out" >/dev/null
    grep -F "[Mac app tests]" <<<"$out" >/dev/null
    grep -F "[QA display and rendered layout]" <<<"$out" >/dev/null
    one=$("$scripts/ci.sh" local --rev HEAD --dry-run --repo-slug example/pacemark --job "Mac app tests")
    [[ $(grep -c "would run: xiabo submit" <<<"$one") == 1 ]]
    ran=$("$scripts/ci.sh" run dev-swift-test --dry-run)
    grep -F -- "--recipe dev-swift-test" <<<"$ran" >/dev/null
    ran=$("$scripts/ci.sh" run --qa --dry-run -- Scripts/dev-run.sh ui-pass --pace-states)
    grep -F -- "--worker local" <<<"$ran" >/dev/null
    grep -F -- "-- Scripts/dev-run.sh ui-pass --pace-states" <<<"$ran" >/dev/null
    if "$scripts/ci.sh" run --dry-run >/dev/null 2>err; then echo "run without a target accepted" >&2; exit 1; fi
    if "$scripts/ci.sh" local --rev HEAD --dry-run --repo-slug example/pacemark --job nope >/dev/null 2>err; then
        echo "unknown job accepted" >&2; exit 1
    fi
    grep -F "Unknown CI job" err >/dev/null; rm -f err
else
    echo "dry-run check skipped: no committed .xiabo/recipes.json at HEAD"
fi
echo "ci tool self-test passed"
