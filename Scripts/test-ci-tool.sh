#!/bin/bash
# Self-test for Scripts/ci.sh: job names, recipes, argument handling and the dry run.
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$scripts")
cd "$root"
PYTHONDONTWRITEBYTECODE=1 python3 -B - "$scripts" <<'PY'
import json, os, subprocess, sys, tempfile, unittest
from pathlib import Path
from unittest import mock
sys.path.insert(0, sys.argv[1])
import precheck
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
        })

    def test_every_job_has_one_recipe_that_replays_it(self):
        self.assertEqual(ci.check_recipes(JOBS, RECIPES), [])

    def test_recipe_drift_is_reported(self):
        self.assertIn("no recipe for job mac-app-tests", ci.check_recipes(JOBS, {k: v for k, v in RECIPES.items() if k != "mac-app-tests"}))
        self.assertIn("recipe extra has no job in ci.yml (use qa-live or dev-* for on-demand runs)", ci.check_recipes(JOBS, {**RECIPES, "extra": {}}))
        self.assertTrue(ci.check_recipes(JOBS, {**RECIPES, "swift-package": {"command": ["true"], "requires": ["os=macos"]}}))

    def test_job_selection(self):
        keys = [k for k, _ in JOBS]
        self.assertEqual(ci.resolve_jobs(JOBS, None), keys)
        self.assertEqual(ci.resolve_jobs(JOBS, ["Mac app tests"]), ["mac-app-tests"])
        self.assertEqual(ci.resolve_jobs(JOBS, ["mac-app-tests", "swift-package", "swift-package"]), keys)
        with self.assertRaises(ci.CIError):
            ci.resolve_jobs(JOBS, ["nope"])

    def test_only_the_graphical_jobs_are_pinned(self):
        pins = {k: (v.get("ci") or {}).get("pin") for k, v in RECIPES.items() if k in dict(JOBS)}
        self.assertEqual(pins, {"swift-package": None, "mac-app-tests": "local"})
        argv = ci.xiabo_submit_argv("/r", "abc", "qa-live", RECIPES["qa-live"])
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
        self.assertIn("recipe stray has no job in ci.yml (use qa-live or dev-* for on-demand runs)", ci.check_recipes(JOBS, {**RECIPES, "stray": {"command": ["x"], "requires": ["os=macos"]}}))

    def test_adhoc_command_form(self):
        argv = ci.xiabo_adhoc_argv("/r", "abc", ["Scripts/dev-run.sh", "ui-pass", "--pace-states"], pin_local=True)
        self.assertEqual(argv[argv.index("--"):], ["--", "Scripts/dev-run.sh", "ui-pass", "--pace-states"])
        self.assertEqual(argv[argv.index("--worker") + 1], "local")
        self.assertEqual([argv[i + 1] for i, a in enumerate(argv) if a == "--requires"], ["os=macos", "xcode=27"])
        self.assertNotIn("--worker", ci.xiabo_adhoc_argv("/r", "abc", ["true"], pin_local=False))


class Train(unittest.TestCase):
    def test_order_and_conflict(self):
        with tempfile.TemporaryDirectory() as root:
            def git(*args):
                return ci.run(["git", *args], cwd=root, env={**os.environ, **ci.MERGE_IDENTITY}).stdout.strip()

            def commit(name, path, value):
                Path(root, path).write_text(value)
                git("add", ".")
                git("commit", "-qm", name)
                return git("rev-parse", "HEAD")

            git("init", "-qb", "main")
            base = commit("base", "one", "base")
            one = commit("one", "one", "change")
            git("checkout", "--detach", base)
            two = commit("two", "two", "separate")
            conflict = commit("conflict", "one", "conflict")
            pr = {"head": {"label": "owner:branch"}, "title": "Title"}
            first = ci.merge_pr(root, base, base, 1, pr, one)
            second = ci.merge_pr(root, base, first, 2, pr, two)
            self.assertEqual(git("rev-list", "--parents", "-1", second).split(), [second, first, two])
            self.assertEqual(git("rev-list", "--parents", "-1", first).split(), [first, base, one])
            self.assertEqual(git("log", "-1", "--format=%s", first), "Merge pull request #1 from owner/branch")
            self.assertEqual(git("show", f"{second}:one"), "change")
            self.assertEqual(git("show", f"{second}:two"), "separate")
            self.assertEqual(second, ci.merge_pr(root, base, first, 2, pr, two))
            with self.assertRaisesRegex(ci.CIError, "PR #3 conflicts"):
                ci.merge_pr(root, base, second, 3, pr, conflict)
            self.assertEqual(git("rev-parse", "HEAD"), conflict)

    def test_main_movement_rebuilds_the_train_and_keeps_status_targets(self):
        args = ci.build_parser().parse_args(["train", "1", "--repo-slug", "o/r"])
        pr = {"state": "open", "head": {"sha": "head"}, "base": {"ref": "main"}, "auto_merge": None}
        finished = {name: ("success", idx, "local", 1) for idx, (_, name) in enumerate(JOBS, 10)}
        calls = []
        def record(root, tested, base, jobs, recipes, timeout, **kw):
            calls.append(("run", tested, base))
            return finished

        with (mock.patch.object(ci, "git", return_value="/r"),
              mock.patch.object(ci, "pull_request", return_value=pr),
              mock.patch.object(ci, "fetch_head", return_value="head"),
              mock.patch.object(ci, "fetch_base", side_effect=["base1", "base2"]),
              mock.patch.object(ci, "main_tip", return_value="base2"),
              mock.patch.object(ci, "merge_pr", side_effect=["train1", "train2"]),
              mock.patch.object(ci, "load_definitions", return_value=(JOBS, RECIPES)),
              mock.patch.object(ci, "run_jobs", side_effect=record),
              mock.patch.object(ci, "post_status", side_effect=lambda repo, target, name, *a, **k: calls.append(("status", target, name))),
              mock.patch.object(ci, "run", return_value=subprocess.CompletedProcess([], 1, "", "")) as run,
              mock.patch.object(ci, "say")):
            # Ancestry check returns 1 (merge needed), final push succeeds.
            run.side_effect = lambda argv, **kw: subprocess.CompletedProcess(argv, 1 if argv[1] == "merge-base" else 0, "", "")
            self.assertEqual(ci.command_train(args), 0)
            pushes = [call.args[0][-1] for call in run.call_args_list if call.args[0][1] == "push"]
            self.assertIn("train2:refs/heads/main", pushes)
            self.assertNotIn("train1:refs/heads/main", pushes)
        self.assertEqual([call for call in calls if call[0] == "run"], [("run", "train1", "base1"), ("run", "train2", "base2")])
        self.assertEqual([call[1] for call in calls if call[0] == "status"], ["train1", "train1", "train2", "train2", "head", "head"])


class Precheck(unittest.TestCase):
    def test_changed_test_file_includes_multiple_suites(self):
        suites = precheck.suites_for(precheck.APP_TESTS, [precheck.APP_TESTS / "AccountsSettingsInteractionTests.swift"], ())
        self.assertIn("AccountsSettingsInteractionTests", suites)
        self.assertIn("SettingsWaitingRowTests", suites)

    def test_source_change_matches_tests_at_file_stem(self):
        jobs = precheck.plan([Path("Sources/PacemarkApp/SettingsNavigation.swift")])
        self.assertIn("mac-app-tests", jobs)
        self.assertIn("SettingsNavigationTests", jobs["mac-app-tests"])
        self.assertEqual(precheck.plan([Path("docs/ci.md")]), {"swift-package": []})


class Arguments(unittest.TestCase):
    def parse(self, *argv):
        return ci.build_parser().parse_args(argv)

    def test_targets(self):
        self.assertEqual(self.parse("local", "--pr", "7", "--job", "Mac app tests").pr, 7)
        self.assertEqual(self.parse("local", "--rev", "abc").rev, "abc")
        for bad in (("local",), ("local", "--pr", "1", "--rev", "x"), ("status",), ("nope", "--pr", "1")):
            with self.assertRaises(SystemExit), open(os.devnull, "w") as sink:
                import contextlib
                with contextlib.redirect_stderr(sink):
                    self.parse(*bad)


unittest.main(argv=["ci-tool"], verbosity=1, exit=True)
PY

# The dry run needs no network, xiabo or credentials.
if git cat-file -e "HEAD:Scripts/precheck.sh" 2>/dev/null; then
    out=$("$scripts/ci.sh" local --rev HEAD --dry-run --repo-slug example/pacemark)
    grep -F "would run: xiabo submit" <<<"$out" >/dev/null
    [[ $(grep -c "would run: xiabo submit" <<<"$out") == 2 ]]
    [[ $(grep -c -- "--worker local --check mac-app-tests" <<<"$out") == 1 ]]
    [[ $(grep -c "would post status success" <<<"$out") == 2 ]]
    grep -F -- "--profile pacemark-ci-swift-package" <<<"$out" >/dev/null
    grep -F "[swift build + swift test]" <<<"$out" >/dev/null
    grep -F "[Mac app tests]" <<<"$out" >/dev/null
    one=$("$scripts/ci.sh" local --rev HEAD --dry-run --repo-slug example/pacemark --job "Mac app tests")
    [[ $(grep -c "would run: xiabo submit" <<<"$one") == 1 ]]
    ran=$("$scripts/ci.sh" run dev-swift-test --dry-run)
    grep -F -- "--recipe dev-swift-test" <<<"$ran" >/dev/null
    ran=$("$scripts/ci.sh" run --qa --dry-run -- Scripts/dev-run.sh ui-pass --pace-states)
    grep -F -- "--worker local" <<<"$ran" >/dev/null
    grep -F -- "-- Scripts/dev-run.sh ui-pass --pace-states" <<<"$ran" >/dev/null
    err=$(mktemp)
    trap 'rm -f "$err"' EXIT
    if "$scripts/ci.sh" run --dry-run >/dev/null 2>"$err"; then echo "run without a target accepted" >&2; exit 1; fi
    if "$scripts/ci.sh" local --rev HEAD --dry-run --repo-slug example/pacemark --job nope >/dev/null 2>"$err"; then
        echo "unknown job accepted" >&2; exit 1
    fi
    grep -F "Unknown CI job" "$err" >/dev/null
else
    echo "dry-run check skipped: no committed .xiabo/recipes.json at HEAD"
fi
echo "ci tool self-test passed"
