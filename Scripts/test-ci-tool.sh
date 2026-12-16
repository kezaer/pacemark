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
import ci_workspace
import ci_retry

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

    def test_the_package_job_stays_off_the_graphical_runner(self):
        pins = {k: (v.get("ci") or {}).get("pin") for k, v in RECIPES.items() if k in dict(JOBS)}
        self.assertEqual(pins, {"swift-package": "air", "mac-app-tests": "local"})
        argv = ci.xiabo_submit_argv("/r", "abc", "qa-live", RECIPES["qa-live"])
        self.assertEqual(argv[argv.index("--worker") + 1], "local")
        argv = ci.xiabo_submit_argv("/r", "abc", "swift-package", RECIPES["swift-package"])
        self.assertEqual(argv[argv.index("--worker") + 1], "air")
        self.assertEqual(ci.xiabo_submit_argv("/r", "abc", "mac-app-tests", RECIPES["mac-app-tests"], "air")[-2:], ["--worker", "air"])


class Statuses(unittest.TestCase):
    def test_description_round_trips(self):
        text = ci.describe_status("success", job_id=12, runner="air", tested="1" * 40, base="2" * 40, seconds=754)
        self.assertLessEqual(len(text), 140)
        self.assertEqual(ci.parse_status_description(text), {"job": 12, "runner": "air", "merge": "1" * 40, "base": "2222222", "rev": None})
        rev = ci.describe_status("failure", job_id=3, runner="local", tested="a" * 40, base=None)
        self.assertEqual(ci.parse_status_description(rev)["rev"], "a" * 40)
        self.assertIsNone(ci.parse_status_description("Build succeeded"))

    def test_xiabo_states(self):
        self.assertEqual([ci.state_for(s) for s in ("passed", "failed", "unresolved", "withdrawn")], ["success", "failure", "error", "error"])

    def reports(self, statuses, runs):
        return ci.latest_reports(["Mac app tests"], statuses, runs)

    def test_newest_source_wins_and_base_must_be_current(self):
        base, tested = "b" * 40, "a" * 40
        local = {"context": "Mac app tests", "state": "success", "updated_at": "2026-12-09T11:00:00Z",
                 "description": ci.describe_status("success", job_id=1, runner="local", tested=tested, base=base)}
        hosted = {"name": "Mac app tests", "status": "completed", "conclusion": "failure", "head_sha": tested,
                  "started_at": "2026-12-09T09:00:00Z", "completed_at": "2026-12-09T09:30:00Z"}
        fresh = lambda sha: sha == tested
        rows, problems = ci.assess(self.reports([local], [hosted]), fresh)
        self.assertEqual((rows[0][1], problems), ("xiabo", []))
        _, problems = ci.assess(self.reports([local], [hosted]), lambda _: False)
        self.assertEqual(problems, ["Mac app tests: result does not contain the current base"])
        newer = dict(hosted, started_at="2026-12-09T12:00:00Z", completed_at="2026-12-09T12:10:00Z")
        rows, problems = ci.assess(self.reports([local], [newer]), fresh)
        self.assertEqual(rows[0][1], "github")
        self.assertEqual(problems, ["Mac app tests: latest report is failure (github)"])
        _, problems = ci.assess(self.reports([local], [dict(newer, conclusion="success", head_sha="c" * 40)]), fresh)
        self.assertEqual(problems, ["Mac app tests: result does not contain the current base"])
        self.assertEqual(ci.assess(self.reports([], []), fresh)[1], ["Mac app tests: no report for this head"])

    def test_raw_and_hosted_commits_use_actual_ancestry(self):
        with tempfile.TemporaryDirectory() as root:
            def git(*args):
                return ci.run(["git", *args], cwd=root, env={**os.environ, **ci.MERGE_IDENTITY}).stdout.strip()
            git("init", "-qb", "main")
            git("commit", "--allow-empty", "-qm", "old")
            old = git("rev-parse", "HEAD")
            git("commit", "--allow-empty", "-qm", "new")
            base = git("rev-parse", "HEAD")
            hosted = {"name": "Mac app tests", "status": "completed", "conclusion": "success", "head_sha": old,
                      "started_at": "2027-01-01T10:00:00Z"}
            raw = {"context": "Mac app tests", "state": "success",
                   "description": ci.describe_status("success", job_id=1, runner="local", tested=old, base=None)}
            fresh = lambda tested: ci.contains_base(root, base, tested)
            self.assertTrue(fresh(base))
            for reports in (self.reports([raw], []), self.reports([], [hosted])):
                self.assertEqual(ci.assess(reports, fresh)[1], ["Mac app tests: result does not contain the current base"])


class RetryTests(unittest.TestCase):
    def test_swift_retries_only_failed_names_once_and_requires_a_matching_pass(self):
        case = '<testcase classname="Core.Suite" name="check()">{}</testcase>'
        first = case.format("<failure/>") + '<testcase classname="Core.Suite" name="other()"/>'
        for status, retry, expected in [(0, case.format(""), 0), (1, first, 1), (0, "", 1),
                                        (0, case.format("<skipped/>"), 1)]:
            with self.subTest(retry=retry), tempfile.TemporaryDirectory() as folder:
                commands = []
                def execute(argv):
                    commands.append(argv)
                    xml = first if len(commands) == 1 else retry
                    path = Path(argv[argv.index("--xunit-output") + 1])
                    path.write_text("<testsuite/>")
                    path.with_name(path.stem + "-swift-testing.xml").write_text(f"<testsuite>{xml}</testsuite>")
                    return subprocess.CompletedProcess(argv, 1 if len(commands) == 1 else status)

                with mock.patch.object(ci_retry.subprocess, "run", side_effect=execute), mock.patch("builtins.print") as log:
                    self.assertEqual(ci_retry.run(["swift", "test", "--parallel"], Path(folder)), expected)
                self.assertEqual(len(commands), 2)
                self.assertEqual(commands[1][-2:], ["--filter", r"^(Core\.Suite/check\(\))$"])
                self.assertEqual(mock.call("FLAKY: Core.Suite/check()") in log.call_args_list, expected == 0)

    def test_build_failure_without_test_results_stops(self):
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(ci_retry.subprocess, "run") as run:
            run.return_value.returncode = 1
            self.assertEqual(ci_retry.run(["swift", "test"], Path(folder)), 1)
            run.assert_called_once()

    def test_mac_replaces_the_cold_host_selector(self):
        def report(result):
            return json.dumps({"testNodes": [{"nodeType": "Test Plan", "children": [
                {"nodeType": "Test Case", "nodeIdentifier": "Cold/check()", "result": result}]}]})

        commands = []
        def execute(argv):
            commands.append(argv)
            Path(argv[argv.index("-resultBundlePath") + 1]).mkdir()
            return subprocess.CompletedProcess(argv, 65 if len(commands) == 1 else 0)

        with tempfile.TemporaryDirectory() as folder, mock.patch.object(ci_retry.subprocess, "run", side_effect=execute), \
             mock.patch.object(ci_retry.subprocess, "check_output", side_effect=[report("Failed"), report("Passed")]), \
             mock.patch("builtins.print") as log:
            self.assertEqual(ci_retry.run(["xcodebuild", "-only-testing:PacemarkAppTests/Cold", "test"], Path(folder)), 0)
        self.assertEqual(len(commands), 2)
        self.assertEqual([a for a in commands[1] if a.startswith("-only-testing:")],
                         ["-only-testing:PacemarkAppTests/Cold/check()"])
        log.assert_any_call("FLAKY: Cold/check()")

    def test_train_prints_every_flake_and_preserves_status_ancestry(self):
        lines = ["FLAKY: A/x()", "FLAKY: B/y()"] + ["later"] * 60
        with mock.patch.object(ci, "job_log", return_value=("log", lines)), mock.patch.object(ci, "say") as say, \
             mock.patch.object(ci, "post_status") as post:
            result = ci.summarize_job(1, {"state": "passed", "detail": "done"}, "job")
            ci.report("repo", ["head"], "job", result, "a" * 40, "b" * 40)
        for line in lines[:2]:
            say.assert_any_call(line)
        description = post.call_args.args[4]
        self.assertIn("passed; flaky: A/x(), B/y()", description)
        self.assertEqual(ci.parse_status_description(description)["merge"], "a" * 40)
        long = ci.describe_status("success", job_id=1, runner="local", tested="a" * 40, base="b" * 40,
                                  flaky=["Suite/" + "x" * 150])
        self.assertLessEqual(len(long), 140)
        self.assertEqual(ci.parse_status_description(long)["merge"], "a" * 40)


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
        head = "a" * 40
        args = ci.build_parser().parse_args(["train", f"1@{head}", "--repo-slug", "o/r"])
        pr = {"state": "open", "head": {"sha": head, "repo": {"id": 1}},
              "base": {"ref": "main", "repo": {"id": 1}}, "auto_merge": None}
        finished = {name: ("success", idx, "local", 1, ()) for idx, (_, name) in enumerate(JOBS, 10)}
        calls = []
        def record(root, tested, base, jobs, recipes, timeout, **kw):
            calls.append(("run", tested, base))
            return finished

        with (mock.patch.object(ci, "git", return_value="/r"),
              mock.patch.object(ci, "pull_request", return_value=pr),
              mock.patch.object(ci, "fetch_head", return_value=head),
              mock.patch.object(ci, "verify_landed", side_effect=lambda *a: calls.append(("verified",)) or 0),
              mock.patch.object(ci, "fetch_base", side_effect=["base1", "base2"]),
              mock.patch.object(ci, "main_tip", return_value="base2"),
              mock.patch.object(ci, "merge_pr", side_effect=["train1", "train2"]),
              mock.patch.object(ci, "load_definitions", return_value=(JOBS, RECIPES)),
              mock.patch.object(ci, "run_jobs", side_effect=record),
              mock.patch.object(ci, "post_status", side_effect=lambda repo, target, name, *a, **k: calls.append(("status", target, name))),
              mock.patch.object(ci, "run", return_value=subprocess.CompletedProcess([], 1, "", "")) as run,
              mock.patch.object(ci, "say")):
            # Ancestry check returns 1 (merge needed), final push succeeds.
            def git_command(argv, **kwargs):
                if argv[-1] == "train2:refs/heads/main":
                    calls.append(("push",))
                return subprocess.CompletedProcess(argv, 1 if argv[1] == "merge-base" else 0, "", "")
            run.side_effect = git_command
            self.assertEqual(ci.command_train(args), 0)
            pushes = [call.args[0][-1] for call in run.call_args_list if call.args[0][1] == "push"]
            self.assertIn("train2:refs/heads/main", pushes)
            self.assertNotIn("train1:refs/heads/main", pushes)
        self.assertEqual([call for call in calls if call[0] == "run"], [("run", "train1", "base1"), ("run", "train2", "base2")])
        self.assertEqual([call[1] for call in calls if call[0] == "status"], ["train1", "train1", "train2", "train2", head, head])
        self.assertEqual(calls[-2:], [("push",), ("verified",)])

    def test_fork_or_changed_head_never_reaches_fetch_or_submission(self):
        head = "a" * 40
        cases = [
            (["local", "--pr", "1", "--dry-run"], head, 2, "hosted GitHub Actions"),
            (["train", f"1@{head}", "--dry-run"], head, 2, "hosted GitHub Actions"),
            (["train", f"1@{head}"], "b" * 40, 1, "expected reviewed head"),
        ]
        for argv, actual, repo, error in cases:
            with self.subTest(argv=argv):
                args = ci.build_parser().parse_args([*argv, "--repo-slug", "o/r"])
                pr = {"head": {"sha": actual, "repo": {"id": repo}}, "base": {"ref": "main", "repo": {"id": 1}}}
                with (mock.patch.object(ci, "pull_request", return_value=pr),
                      mock.patch.object(ci, "fetch_base") as fetch_base,
                      mock.patch.object(ci, "fetch_head") as fetch_head,
                      mock.patch.object(ci, "run_jobs") as jobs):
                    with self.assertRaisesRegex(ci.CIError, error):
                        getattr(ci, f"command_{args.command}")(args)
                    fetch_base.assert_not_called()
                    fetch_head.assert_not_called()
                    jobs.assert_not_called()

    def test_post_push_head_mismatch_is_partial(self):
        reviewed, actual = "a" * 40, "b" * 40
        with (mock.patch.object(ci, "api", return_value={"head": {"sha": actual}, "merged": True, "state": "closed"}),
              mock.patch.object(ci.time, "sleep"),
              mock.patch.object(ci, "say") as say):
            self.assertEqual(ci.verify_landed("o/r", [(1, reviewed)], "tip"), 1)
            output = " ".join(call.args[0] for call in say.call_args_list)
        self.assertIn("PARTIAL: main advanced", output)
        self.assertIn(f"PR #1: expected merged at {reviewed}", output)
        self.assertNotIn("PASSED", output)


class Workspace(unittest.TestCase):
    def test_failed_command_invalidates_the_marker(self):
        with tempfile.TemporaryDirectory() as temp:
            cache = Path(temp)
            (cache / "swift-package" / ".git").mkdir(parents=True)
            marker = cache / "swift-package.inputs"
            marker.write_text("tool\nsdk\ninputs")
            with (mock.patch.object(ci_workspace, "checked", side_effect=["rev", "", "tool", "sdk", "inputs", "", ""]) as check,
                  mock.patch.object(ci_workspace.subprocess, "run", side_effect=subprocess.CalledProcessError(1, ["ruby"]))):
                with self.assertRaises(subprocess.CalledProcessError):
                    ci_workspace.workspace("swift-package", "base", "ci", [], cache, 0)
            self.assertIn("-e", check.call_args.args)
            self.assertFalse(marker.exists())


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

    def test_unmapped_sources_and_top_level_tests_run_the_whole_target(self):
        self.assertIsNone(precheck.plan([Path("Sources/PacemarkCore/Models/BrandColorValues.swift")])["swift-package"])
        self.assertIsNone(precheck.plan([Path("Tests/PacemarkCoreTests/PacemarkImportTests.swift")])["swift-package"])

    def test_shared_ui_enables_hosted_tests(self):
        jobs = precheck.plan([Path("Sources/PacemarkSharedUI/DesignSystem/PDSFittedColumns.swift")])
        self.assertIn("MenuBarFittedColumnsTests", jobs["mac-app-tests"])

    def test_precheck_sends_the_merge_base_to_fresh_workers(self):
        with (mock.patch.object(ci, "git", side_effect=["/root", "", "head", "merge-base"]),
              mock.patch.object(ci, "fetch_base", return_value="advanced-main"),
              mock.patch.object(ci, "run", return_value=subprocess.CompletedProcess([], 0, "", "")) as run,
              mock.patch.object(ci, "load_definitions", return_value=(JOBS, RECIPES)),
              mock.patch.object(precheck.subprocess, "run") as lint,
              mock.patch.object(ci, "submit", return_value=42) as submit,
              mock.patch.object(ci, "wait_for_jobs", return_value={42: {}}),
              mock.patch.object(ci, "summarize_job", return_value=("success", 42, "local", 1, ()))):
            self.assertEqual(precheck.precheck(1), 0)
        self.assertEqual(run.call_args.args[0][-2:], ["merge-base", "head"])
        self.assertEqual(lint.call_args.args[0], ["Scripts/ci-checks.sh", "merge-base"])
        self.assertEqual(submit.call_args.args[0][-2:], ["merge-base", "precheck"])


class Arguments(unittest.TestCase):
    def parse(self, *argv):
        return ci.build_parser().parse_args(argv)

    def test_targets(self):
        self.assertEqual(self.parse("local", "--pr", "7", "--job", "Mac app tests").pr, 7)
        self.assertEqual(self.parse("local", "--rev", "abc").rev, "abc")
        self.assertEqual(self.parse("train", f"7@{'a' * 40}").prs, [(7, "a" * 40)])
        for bad in (("train", "7"), ("train", "7@deadbee"), ("local",), ("local", "--pr", "1", "--rev", "x"), ("status",), ("nope", "--pr", "1")):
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
    grep -F "· rev $(git rev-parse HEAD)" <<<"$out" >/dev/null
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
