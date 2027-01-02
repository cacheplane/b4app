"""CI skips its macOS jobs only for a change it is sure they cannot read."""
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import textwrap
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ci_scope import scope  # noqa: E402

SCRIPT = Path(__file__).resolve().parents[1] / "ci_scope.py"


class ScopeTests(unittest.TestCase):
    def test_only_proven_irrelevant_paths_skip_a_suite(self):
        for path, jobs in [
            ("docs/decisions/x.md", set()), ("README.md", set()), ("Infra/main.tf", set()),
            ("Hub/crates/foo.rs", {"hub"}), ("Sources/Coordinator/Router.swift", {"apple", "apps"}),
            ("Tests/CoordinatorTests/Tests.swift", {"apple"}),
            ("Tests/ClaudeAdapterTests/Fixtures/fake-claude.py", {"apple", "apps"}),
            ("Tests/B4AdapterTests/Fixtures/a", {"apple", "apps"}),
            ("Tests/macOSSmoke/Host/a.swift", {"apple", "apps"}),
            ("Tests/B4Runtime/package-lock.json", {"apple", "runtime"}),
            ("Sources/WorkspaceUI/A.swift", {"apple", "apps", "layout"}),
            ("Sources/WorkspaceProtocol/A.swift", {"apple", "apps", "layout"}),
            ("Apps/iOS/B4App/SyncBanner.swift", {"apple", "apps", "layout"}),
            ("Tests/iOSLayout/Harness/A.swift", {"apple", "layout"}),
            ("Tests/iOSLayout/UITests/Screen.swift", {"apple", "layout"}),
            ("Tests/iOSLayout/project.yml", {"apple", "layout"}),
            ("Tests/iOSLayoutOther/File.swift", {"apple", "apps", "layout"}),
            ("Tests/Fixtures/sync/relay.json", self.all_jobs),
            ("Package.swift", {"apple", "apps", "layout"}),
            ("Scripts/test-swift.sh", {"apple"}), ("Scripts/tests/test_swift_batches.py", set()),
            ("Scripts/ci_database_batch.py", set()), ("Scripts/tests/test_ci_database_batch.py", set()),
            ("Scripts/ci_timings.py", set()), ("Scripts/tests/test_ci_timings.py", set()),
            ("Scripts/ci_compare.py", set()), ("Scripts/tests/test_ci_compare.py", set()),
            ("Scripts/ci_timings.py.bak", self.all_jobs), ("Scripts/ci_resources.py", self.all_jobs),
            ("Scripts/ci_scope.py", self.all_jobs), (".github/workflows/ci.yml", self.all_jobs),
            ("Hubris/x", self.all_jobs), ("docs", self.all_jobs), ("Hub/../Sources/x", self.all_jobs),
            ("/Hub/x", self.all_jobs), ("Tests/Other/x", {"apple", "apps", "layout"}),
        ]:
            self.assertEqual(scope([path, "docs/notes.md"]), jobs, path)

    all_jobs = {"apple", "apps", "layout", "runtime", "hub"}

    def test_record_tooling_keeps_lint_and_takes_the_union_with_other_inputs(self):
        records = ["Scripts/docs-index.sh", "Scripts/check_docs.py", "Scripts/tests/docs-index.bats"]
        self.assertEqual(scope(records + ["docs/decisions/D-001-test.md"]), set())
        self.assertEqual(scope(records + ["Hub/Cargo.lock"]), {"hub"})
        self.assertEqual(scope(records + ["Sources/WorkspaceUI/File.swift"]), {"apple", "apps", "layout"})
        for path in ["Scripts/check_docs.py.bak", "Scripts/tests/other.bats", "Scripts/build.sh"]:
            self.assertEqual(scope(records + [path]), self.all_jobs)

    def test_layout_inputs_keep_format_lint_and_combine_with_app_inputs(self):
        files = ["Tests/iOSLayout/UITests/Screen.swift", "docs/note.md"]
        self.assertEqual(scope(files), {"apple", "layout"})
        for path in ["Apps/macOS/View.swift", "Sources/WorkspaceUI/View.swift", "Tests/macOSSmoke/Test.swift"]:
            self.assertEqual(scope(files + [path]), {"apple", "apps", "layout"})
        self.assertEqual(scope(files + ["Hub/Cargo.lock"]), {"apple", "layout", "hub"})

    def test_a_rename_or_multiple_queued_changes_take_the_union(self):
        self.assertEqual(scope(["Scripts/test-swift.sh", "Tests/iOSLayout/Harness/App.swift"]),
                         {"apple", "layout"})
        self.assertEqual(scope(["Scripts/ci_compare.py", "Sources/Coordinator/Router.swift"]),
                         {"apple", "apps"})
        self.assertEqual(scope(["Hub/lib.rs", "Sources/WorkspaceUI/x.swift", "Tests/B4Runtime/x"]),
                         self.all_jobs)
        self.assertEqual(scope(["docs/x", "Sources/WorkspaceUI/x.swift"]), {"apple", "apps", "layout"})

    def test_the_command_takes_complete_nul_terminated_git_paths_or_runs_everything(self):
        def run(data):
            out = subprocess.run([sys.executable, str(SCRIPT)], input=data, check=True, capture_output=True)
            values = dict(line.split("=") for line in out.stdout.decode().splitlines())
            self.assertEqual(set(values), self.all_jobs)
            self.assertLessEqual(set(values.values()), {"true", "false"})
            return {name for name, value in values.items() if value == "true"}
        self.assertEqual(run(b"docs/a.md\0Hub/b.rs\0"), {"hub"})
        self.assertEqual(run(b"Sources/WorkspaceUI/one\ndocs/y\0"), {"apple", "apps", "layout"})
        for data in [b"", b"docs/a", b"docs/a\0\0", b"docs/a\0other"]:
            self.assertEqual(run(data), self.all_jobs)


class WorkflowTests(unittest.TestCase):
    """The workflow skips macOS jobs only on the script's explicit no, and never a required check."""

    def setUp(self):
        text = (Path(__file__).resolve().parents[2] / ".github/workflows/ci.yml").read_text()
        names = ["scope", "b4-runtime", "lint", "package", "app-builds", "ios-layout",
                 "queue-mac", "package-result", "apps", "ios-layout-result", "hub", "hub-result"]
        starts = [text.index(f"\n  {name}:\n") for name in names]
        self.assertEqual(starts, sorted(starts))
        self.jobs = {name: text[start:end] for name, start, end in zip(names, starts, starts[1:] + [len(text)])}

    def shellcheck_step(self):
        return self.jobs["lint"].split("      - name: Install shellcheck", 1)[1].split("      - name:", 1)[0]

    def test_shellcheck_install_does_not_depend_on_runner_package_feeds(self):
        install = self.shellcheck_step()
        self.assertNotRegex(install, r"\bapt(-get)?\s+(update|install)\b")
        self.assertRegex(install, r"releases/download/v(\d+\.\d+\.\d+)/shellcheck-v\1\.linux\.x86_64\.tar\.xz")
        self.assertIn('>> "$GITHUB_PATH"', install)

    def test_shellcheck_bad_download_stops_before_extraction(self):
        script = textwrap.dedent(self.shellcheck_step().split("        run: |\n", 1)[1])
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "path"
            # Run the workflow shell offline. Any attempt to extract an unverified archive is a failure.
            stubs = """
                curl() { echo corrupt > "$RUNNER_TEMP/shellcheck.tar.xz"; }
                tar() { touch "$RUNNER_TEMP/extracted"; }
            """
            result = subprocess.run(["bash", "-e", "-c", stubs + script], capture_output=True, text=True,
                                    env={"RUNNER_TEMP": temp, "GITHUB_PATH": str(path), "PATH": "/usr/bin:/bin:/sbin"})
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("FAILED", result.stdout + result.stderr)
            self.assertFalse((Path(temp) / "extracted").exists())
            self.assertFalse(path.exists())

    def test_one_queue_mac_three_parallel_macs_and_the_same_scope(self):
        macos = [name for name, job in self.jobs.items() if "runs-on: macos-26" in job]
        self.assertEqual(macos, ["package", "app-builds", "ios-layout", "queue-mac"])
        for name in macos:
            op = "==" if name == "queue-mac" else "!="
            key = {"app-builds": "apps", "ios-layout": "layout"}.get(name, "apple")
            guard = "" if name == "queue-mac" else "needs.scope.outputs.superseded != 'true' && "
            self.assertIn("    needs: scope\n    if: ${{ !cancelled() && " + guard + "github.event_name "
                          + op + " 'merge_group' && needs.scope.outputs." + key + " != 'false' }}\n",
                          self.jobs[name], name)
        self.assertIn("timeout-minutes: 120\n", self.jobs["queue-mac"])

    def test_pr_guard_precedes_scope_and_rechecks_only_reused_scope(self):
        scope = self.jobs["scope"]
        self.assertIn("superseded: ${{ steps.pr-head.outputs.superseded }}", scope)
        self.assertIn("attempt: ${{ github.run_attempt }}", scope)
        self.assertIn("if: github.event_name == 'pull_request'", scope)
        self.assertIn("PR_HEAD: ${{ github.event.pull_request.head.sha }}", scope)
        self.assertIn("PR_UPDATED: ${{ github.event.pull_request.updated_at }}", scope)
        self.assertIn("pull-requests: read", scope)
        self.assertLess(scope.index("Scripts/ci_pr_checkpoint.py"), scope.index("- name: Decide"))
        self.assertNotIn("continue-on-error", scope)
        runtime = self.jobs["b4-runtime"]
        self.assertIn("if: github.event_name == 'pull_request' && needs.scope.outputs.attempt != github.run_attempt", runtime)
        self.assertIn("env: *pr-event", runtime)
        self.assertIn("working-directory: .", runtime)
        self.assertLess(runtime.index("Scripts/ci_pr_checkpoint.py"), runtime.index("setup-node"))
        for name in ("b4-runtime", "hub", "package", "app-builds", "ios-layout"):
            worker = self.jobs[name]
            self.assertIn("permissions: *pr-read", worker)
            self.assertIn("needs.scope.outputs.superseded != 'true'", worker)
            self.assertRegex(worker, r"checkout[^\n]*\n(?:      # [^\n]*\n)?      - [&*]retry-head")
        for name in ("build-mac", "smoke"):
            step = self.jobs["app-builds"].split("      - &" + name + "\n")[1].split("      - ", 1)[0]
            self.assertIn("steps.retry-head.outcome != 'failure'", step)

    def test_only_the_queue_checks_before_expensive_phases(self):
        command = 'run: python3 Scripts/ci_queue_checkpoint.py'
        queue = self.jobs["queue-mac"]
        self.assertEqual(queue.count(command), 5)
        self.assertIn("actions: read", queue)
        self.assertIn("pull-requests: read", queue)
        for phase in ("swift-build", "start-postgres", "swift-tests", "install-xcodegen", "restore-layout"):
            self.assertIn(command + "\n      - *" + phase, queue)
        for phase in ("start-postgres", "swift-tests"):
            check = queue.split("      - *" + phase, 1)[0].rsplit("      - name:", 1)[1]
            self.assertIn("if: success() && vars.B4APP_QUEUE_FULL != 'true'\n", check)
            self.assertIn("GH_TOKEN: ${{ github.token }}", check)
        self.assertIn("if: always() && steps.start-db.outcome == 'success'", queue)
        for name in ("package", "app-builds", "ios-layout"):
            self.assertNotIn(command, self.jobs[name])
        # These steps explicitly run on failure. A stopped queue must not restart them.
        for anchor in ("build-mac", "smoke"):
            step = self.jobs["app-builds"].split("      - &" + anchor + "\n")[1].split("      - ", 1)[0]
            self.assertIn("github.event_name != 'merge_group' || steps.ios-app.outcome == 'success' "
                          "|| steps.ios-app.outcome == 'failure'", step)

    def test_queue_reuses_the_full_parallel_step_set_in_order(self):
        # Every step except clean main cache publication must be shared. Repeated setup
        # appears once. A newly added unanchored test must fail this check.
        expected = []
        definitions = {"retry-head": self.jobs["b4-runtime"].split("- &retry-head", 1)[1].split("      - ", 1)[0]}
        for name in ("package", "app-builds", "ios-layout"):
            steps = self.jobs[name].split("    steps:\n", 1)[1]
            for step in re.split(r"^      - ", steps, flags=re.M)[1:]:
                if step.startswith("name: Save ") and "uses: actions/cache/save@" in step:
                    continue
                anchor = step.splitlines()[0]
                self.assertRegex(anchor, r"^[&*][a-z0-9-]+$")
                key = anchor[1:]
                if anchor.startswith("&"):
                    definitions[key] = step
                self.assertIn(key, definitions)
                if key not in expected:
                    expected.append(key)
        # One step moves: the queue's Simulator boots while the apps build.
        expected.remove("boot-simulator")
        expected.insert(expected.index("generate-project") + 1, "boot-simulator")
        queue = self.jobs["queue-mac"]
        self.assertEqual(re.findall(r"^      - \*(\S+)", queue, re.M), expected)
        self.assertNotIn("actions/cache/save", queue)
        self.assertLess(queue.index("*swift-tests"), queue.index("pg_ctl"))
        self.assertLess(queue.index("pg_ctl"), queue.index("*build-ios"))
        self.assertLess(queue.index("*boot-simulator"), queue.index("*build-ios"))
        self.assertEqual(sum("actions/checkout@" in s for s in definitions.values()), 1)
        self.assertEqual(sum("brew install xcodegen" in s for s in definitions.values()), 1)
        self.assertEqual(sum("path: .spm" in s for s in definitions.values()), 1)

    def test_a_push_runs_everything_and_a_pull_request_asks_the_script(self):
        scope = self.jobs["scope"]
        self.assertIn('git diff --no-renames --name-only -z "$BASE" "$GITHUB_SHA"', scope)
        self.assertIn("github.event.pull_request.base.sha", scope)
        self.assertIn("github.event.merge_group.base_sha", scope)
        self.assertIn('python3 Scripts/ci_scope.py < /dev/null', scope)
        for name in ScopeTests.all_jobs:
            self.assertIn(name + ": ${{ steps.scope.outputs." + name + " }}", scope)

    def test_layout_only_jobs_have_their_shared_xcode_setup(self):
        for anchor in ("install-xcodegen", "xcode-deps"):
            step = self.jobs["app-builds"].split("      - &" + anchor + "\n")[1].split("      - ", 1)[0]
            self.assertIn("if: needs.scope.outputs.apps != 'false' || needs.scope.outputs.layout != 'false'", step)
            for job in ("queue-mac", "ios-layout"):
                self.assertIn("      - *" + anchor + "\n", self.jobs[job])

    def test_queue_skips_only_the_steps_outside_scope(self):
        for name, key, anchors in [
            ("app-builds", "apps", ["install-xcodegen", "xcode-deps", "restore-apps", "restore-smoke",
                                    "generate-project", "build-ios", "build-mac", "smoke", "upload-smoke"]),
            ("app-builds", "layout", ["restore-layout", "boot-simulator", "build-layout", "warm-symbols",
                                       "layout-tests", "layout-trace", "upload-layout"]),
        ]:
            for anchor in anchors:
                step = self.jobs[name].split("      - &" + anchor + "\n")[1].split("      - ", 1)[0]
                self.assertIn("needs.scope.outputs." + key + " != 'false'", step, anchor)

    def test_linux_suites_are_scoped_and_the_required_hub_gate_checks_execution(self):
        self.assertIn("needs.scope.outputs.runtime != 'false'", self.jobs["b4-runtime"])
        self.assertIn("needs.scope.outputs.hub != 'false'", self.jobs["hub"])
        gate = self.jobs["hub-result"]
        self.assertIn("name: Hub (Rust)\n", gate)
        self.assertIn("needs: [scope, hub]\n    if: always()", gate)
        body = textwrap.dedent(gate.split("        run: |\n")[1])
        for scope, expected in [("true", "success"), ("", "success"), ("false", "skipped")]:
            for result in ("success", "skipped", "cancelled", "failure", ""):
                code = subprocess.run(["bash", "-e", "-c", body], env={"HUB": scope, "RESULT": result}).returncode
                self.assertEqual(code == 0, result == expected, (scope, result))

    def test_required_names_and_evidence_come_from_both_routes(self):
        for gate, title, worker, ids in (
            ("package-result", "Package build and tests", "package", ["swift-tests"]),
            ("apps", "macOS and iOS app builds", "app-builds", ["ios-app", "macos-app", "smoke"]),
            ("ios-layout-result", "iOS navigation and banner regression tests", "ios-layout", ["layout-tests"]),
        ):
            block = self.jobs[gate]
            self.assertIn(f"name: {title}\n", block)
            workers = worker + ", app-builds" if gate == "ios-layout-result" else worker
            self.assertIn(f"needs: [scope, {workers}, queue-mac]\n    if: always()\n", block)
            self.assertIn("APPLE: ${{ needs.scope.outputs.apple }}", block)
            key = {"apps": "apps", "ios-layout-result": "layout"}.get(gate, "apple")
            self.assertIn("REQUIRED: ${{ needs.scope.outputs." + key + " }}", block)
            self.assertIn('EXPECTED: "' + " ".join(["success"] * len(ids)) + '"', block)
            for source, prefix in ((worker, "PARALLEL"), ("queue-mac", "QUEUE")):
                self.assertIn(prefix + ": ${{ needs." + source + ".result }}", block)
                outcomes = []
                for step in ids:
                    self.assertIn(step + ": ${{ steps." + step + ".outcome }}", self.jobs[source])
                    outcomes.append("${{ needs." + source + ".outputs." + step + " }}")
                self.assertIn(prefix + '_STEPS: "' + " ".join(outcomes) + '"', block)
            self.assertIn("run: &apple-gate |" if gate == "package-result" else "run: *apple-gate", block)

        builds = self.jobs["app-builds"]
        self.assertIn("ios-app: ${{ steps.ios-app.outcome }}", builds)
        self.assertIn("macos-app: ${{ steps.macos-app.outcome }}", builds)
        self.assertIn("-scheme B4App-iOS ", builds)
        self.assertIn("-scheme B4App-macOS ", builds)
        # Keep macOS evidence even when the iOS build failed. A stopped queue ran neither.
        self.assertIn("id: macos-app\n        if: >-\n          !cancelled() && needs.scope.outputs.apps != 'false'", builds)

    def test_a_split_layout_run_needs_both_macs(self):
        self.assertIn("B4APP_LAYOUT_PART: apps", self.jobs["app-builds"])
        self.assertIn("needs.scope.outputs.apps == 'false' && 'all' || 'rest'", self.jobs["ios-layout"])
        self.assertNotIn("B4APP_LAYOUT_PART", self.jobs["queue-mac"])
        gate = self.jobs["ios-layout-result"]
        self.assertIn("needs.app-builds.outputs.layout-tests", gate)
        body = gate.rsplit("        run: ", 1)[1].splitlines()[0]
        for worker in ("success", "failure", "skipped", ""):
            for step in ("success", "failure", "skipped", ""):
                result = subprocess.run(["bash", "-ec", body], env={"WORKER": worker, "TESTS": step})
                self.assertEqual(result.returncode == 0, worker == step == "success", (worker, step))

    def test_cancelled_pr_workers_skip_artifacts_but_keep_teardown(self):
        guard = "(github.event_name != 'pull_request' || !cancelled())"
        for job, artifact, scope in [
                ("b4-runtime", "b4-runtime-aimock-results", ""),
                ("app-builds", "macos-smoke-results", " && needs.scope.outputs.apps != 'false'"),
                ("app-builds", "ios-layout-results", " && needs.scope.outputs.layout != 'false'")]:
            steps = self.jobs[job].split("      - ")
            upload, = [step for step in steps if artifact in step]
            self.assertIn("if: " + guard + scope + "\n", upload)
        self.assertIn("Stop the Hub test database\n        if: always()", self.jobs["hub"])

    def test_a_push_to_main_is_never_cancelled_by_the_next(self):
        # Main's runs save the build caches at their end; a later merge must not cancel them first.
        text = (Path(__file__).resolve().parents[2] / ".github/workflows/ci.yml").read_text()
        self.assertIn("  cancel-in-progress: ${{ github.event_name == 'merge_group' || "
                      "(github.event_name == 'pull_request' && github.run_attempt == 1) }}\n", text)

    def test_ci_package_and_test_build_use_the_same_debug_settings(self):
        job = self.jobs["package"]
        flags = "--disable-index-store -Xswiftc -gline-tables-only"
        self.assertIn("Swift-build swift build " + flags + "\n", job)
        test_build = next(line for line in job.splitlines() if "Swift-test-build " in line)
        self.assertTrue(test_build.endswith(" " + flags), test_build)
        for step in ("swift-build", "start-postgres"):
            self.assertIn("      - *" + step, self.jobs["queue-mac"])

    def test_swift_cache_contains_a_clean_test_build_before_the_suite_runs(self):
        job = self.jobs["package"]
        start = job.index("      - &start-postgres")
        save = job.index("      - name: Save the SwiftPM build")
        tests = job.index("      - &swift-tests")
        self.assertLess(start, save)
        self.assertLess(save, tests)
        self.assertIn("Swift-test-build swift test --filter", job[start:save])
        self.assertIn("if: success() && github.event_name == 'push' && github.ref == 'refs/heads/main'",
                      job[save:tests])
        self.assertIn("continue-on-error: true", job[save:tests])
        step = job[tests:].split("\n      - ", 1)[0]
        self.assertIn("Swift-tests ./Scripts/test-swift.sh --ci", step)
        self.assertNotIn("continue-on-error", step)

    def test_both_routes_keep_the_timing_numbers_and_never_fail_on_them(self):
        package = self.jobs["package"]
        tests = package.split("      - &swift-tests\n")[1].split("      - ", 1)[0]
        self.assertIn("B4APP_TIMING_DIR: ${{ runner.temp }}/timing\n", tests)
        upload = package.split("      - &upload-timing\n")[1].split("      - ", 1)[0]
        self.assertIn("        if: (github.event_name != 'pull_request' || !cancelled())\n", upload)
        self.assertIn("        continue-on-error: true\n", upload)
        self.assertIn("uses: actions/upload-artifact@", upload)
        self.assertIn("name: swift-timing\n", upload)
        self.assertIn("path: ${{ runner.temp }}/timing\n", upload)
        self.assertIn("if-no-files-found: ignore\n", upload)
        self.assertIn("      - *swift-tests\n      - *upload-timing\n", self.jobs["queue-mac"])

    def test_build_caches_are_saved_from_main_only(self):
        for name in ["package", "app-builds", "ios-layout"]:
            job = self.jobs[name]
            self.assertIn("python3 Scripts/restore_mtimes.py" if name == "package" else "*file-times", job, name)
            restore = "*restore-layout" if name == "ios-layout" else "uses: actions/cache/restore@"
            self.assertIn(restore, job, name)
            self.assertIn("uses: actions/cache/save@", job, name)
            self.assertIn(
                "        if: success() && github.event_name == 'push' && github.ref == 'refs/heads/main'\n",
                job, name)
            self.assertIn("-${{ github.sha }}", job, name)
            # The timestamps are set before anything builds.
            self.assertLess(job.index("file-times"), job.index(restore), name)
            # The always-saving cache step is used only for downloads (.spm, the PostgreSQL archive).
            self.assertNotRegex(job, r"uses: actions/cache@\S+(?: # \S+)?\n        with:\n          path: \|?\n?\s*\.build(\n|/\w*DerivedData)",
                                name)


class CombiningCheckTests(unittest.TestCase):
    """Run the actual shared gate under the runner's shell options."""

    def passes(self, **env):
        text = (Path(__file__).resolve().parents[2] / ".github/workflows/ci.yml").read_text()
        body = text.split("run: &apple-gate |\n", 1)[1].split("\n\n", 1)[0]
        result = subprocess.run(["bash", "--noprofile", "--norc", "-e", "-o", "pipefail",
                                 "-c", textwrap.dedent(body)],
                                env={"PATH": "/usr/bin:/bin", **env}, capture_output=True, text=True)
        return result.returncode == 0

    def test_only_the_selected_job_and_all_of_its_steps_can_pass(self):
        for event, active, inactive in (("merge_group", "QUEUE", "PARALLEL"),
                                        ("pull_request", "PARALLEL", "QUEUE"),
                                        ("push", "PARALLEL", "QUEUE")):
            for count in (1, 3):
                ok = " ".join(["success"] * count)
                steps = active + "_STEPS"
                good = dict(GITHUB_EVENT_NAME=event, APPLE="true", REQUIRED="true", EXPECTED=ok,
                            **{active: "success", inactive: "skipped", steps: ok, inactive + "_STEPS": ""})
                self.assertTrue(self.passes(**good))
                self.assertFalse(self.passes(**{**good, inactive: "success"}))
                for bad in ("failure", "cancelled", "abandoned", "skipped", ""):
                    self.assertFalse(self.passes(**{**good, active: bad}))
                    for index in range(count):
                        values = ok.split()
                        values[index] = bad
                        self.assertFalse(self.passes(**{**good, steps: " ".join(values)}))
                skipped = {**good, active: "skipped", steps: ""}
                self.assertTrue(self.passes(**{**skipped, "APPLE": "false", "REQUIRED": "false"}))
                self.assertFalse(self.passes(**{**skipped, "APPLE": ""}))
                self.assertFalse(self.passes(**{**skipped, "APPLE": "false", "REQUIRED": "false", active: "cancelled"}))

    def test_a_package_only_queue_still_requires_a_successful_worker_and_skipped_ui(self):
        for n in (1, 3):
            good = dict(GITHUB_EVENT_NAME="merge_group", APPLE="true", REQUIRED="false",
                        PARALLEL="skipped", PARALLEL_STEPS="", QUEUE="success", QUEUE_STEPS=" ".join(["skipped"] * n),
                        EXPECTED=" ".join(["success"] * n))
            self.assertTrue(self.passes(**good))
            for key, bad in [("QUEUE", "skipped"), ("QUEUE", "failure"), ("QUEUE_STEPS", ""),
                             ("QUEUE_STEPS", "failure"), ("REQUIRED", ""), ("PARALLEL", "success")]:
                self.assertFalse(self.passes(**{**good, key: bad}))
            pr = {**good, "GITHUB_EVENT_NAME": "pull_request", "QUEUE": "skipped", "QUEUE_STEPS": ""}
            self.assertTrue(self.passes(**pr))
            self.assertFalse(self.passes(**{**pr, "PARALLEL": "failure"}))


if __name__ == "__main__":
    unittest.main()
