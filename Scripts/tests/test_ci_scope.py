"""CI skips its macOS jobs only for a change it is sure they cannot read."""
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import textwrap
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ci_scope import needs_apple  # noqa: E402

SCRIPT = Path(__file__).resolve().parents[1] / "ci_scope.py"


class ScopeTests(unittest.TestCase):
    def test_hub_infra_docs_and_root_markdown_need_no_macos_jobs(self):
        paths = ["Hub/crates/b4hub/src/main.rs", "Infra/main.tf", "docs/decisions/D-001-x.md", "README.md"]
        self.assertFalse(needs_apple(paths, len(paths)))

    def test_one_path_outside_those_trees_runs_everything(self):
        for path in ["Sources/Coordinator/Router.swift", "Tests/Fixtures/sync/changes.json",
                     ".github/workflows/ci.yml", "Scripts/ci_scope.py", "Package.swift", "project.yml",
                     "Tests/README.md", "Hubris/x", "docs", "Hub/../Sources/x.swift", "/Hub/x"]:
            self.assertTrue(needs_apple(["Hub/API.md", path], 2), path)

    def test_a_rename_out_of_a_tree_counts_under_both_names(self):
        self.assertTrue(needs_apple(["docs/notes.md", "Sources/notes.md"], 1))

    def test_a_missing_or_short_list_runs_everything(self):
        self.assertTrue(needs_apple([], 0))
        self.assertTrue(needs_apple([""], 1))
        self.assertTrue(needs_apple(["docs/a.md"], 0))
        self.assertTrue(needs_apple(["docs/a.md", "docs/b.md"], 3001))

    def test_the_command_prints_the_output_line(self):
        def run(text, expected):
            return subprocess.run([sys.executable, str(SCRIPT), "--expected", str(expected)], input=text,
                                  capture_output=True, text=True, check=True).stdout
        self.assertEqual(run("docs/a.md\nHub/b.rs\n", 2), "apple=false\n")
        self.assertEqual(run("docs/a.md\nSources/b.swift\n", 2), "apple=true\n")
        self.assertEqual(run("", 0), "apple=true\n")


class WorkflowTests(unittest.TestCase):
    """The workflow skips macOS jobs only on the script's explicit no, and never a required check."""

    def setUp(self):
        text = (Path(__file__).resolve().parents[2] / ".github/workflows/ci.yml").read_text()
        names = ["scope", "b4-runtime", "lint", "package", "app-builds", "ios-layout",
                 "queue-mac", "package-result", "apps", "ios-layout-result", "hub"]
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
            self.assertIn("    needs: scope\n    if: ${{ !cancelled() && github.event_name "
                          + op + " 'merge_group' && needs.scope.outputs.apple != 'false' }}\n",
                          self.jobs[name], name)
        self.assertIn("timeout-minutes: 90\n", self.jobs["queue-mac"])

    def test_queue_reuses_the_full_parallel_step_set_in_order(self):
        # Every step except clean main cache publication must be shared. Repeated setup
        # appears once. A newly added unanchored test must fail this check.
        expected = []
        definitions = {}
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
        queue = self.jobs["queue-mac"]
        self.assertEqual(re.findall(r"^      - \*(\S+)", queue, re.M), expected)
        self.assertNotIn("actions/cache/save", queue)
        self.assertLess(queue.index("*swift-tests"), queue.index("pg_ctl"))
        self.assertLess(queue.index("pg_ctl"), queue.index("*build-ios"))
        self.assertLess(queue.index("*smoke"), queue.index("*boot-simulator"))
        self.assertEqual(sum("actions/checkout@" in s for s in definitions.values()), 1)
        self.assertEqual(sum("brew install xcodegen" in s for s in definitions.values()), 1)
        self.assertEqual(sum("path: .spm" in s for s in definitions.values()), 1)

    def test_a_push_runs_everything_and_a_pull_request_asks_the_script(self):
        scope = self.jobs["scope"]
        self.assertIn('if [ "$GITHUB_EVENT_NAME" != pull_request ]; then\n            echo "apple=true"', scope)
        self.assertIn(".filename, (.previous_filename // empty)", scope)
        self.assertIn('python3 Scripts/ci_scope.py --expected "$CHANGED_FILES"', scope)

    def test_required_names_and_evidence_come_from_both_routes(self):
        for gate, title, worker, ids in (
            ("package-result", "Package build and tests", "package", ["swift-tests"]),
            ("apps", "macOS and iOS app builds", "app-builds", ["ios-app", "macos-app", "smoke"]),
            ("ios-layout-result", "iOS navigation and banner regression tests", "ios-layout", ["layout-tests"]),
        ):
            block = self.jobs[gate]
            self.assertIn(f"name: {title}\n", block)
            self.assertIn(f"needs: [scope, {worker}, queue-mac]\n    if: always()\n", block)
            self.assertIn("APPLE: ${{ needs.scope.outputs.apple }}", block)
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
        # The macOS build runs whatever the iOS build did.
        self.assertIn("        id: macos-app\n        if: ${{ !cancelled() }}\n", builds)
        for name, job in self.jobs.items():
            self.assertNotIn("-Beta", job, name)

    def test_smoke_and_both_builds_share_setup_and_keep_their_own_caches(self):
        builds = self.jobs["app-builds"]
        for step in ("*checkout-mac", "brew install xcodegen", "*file-times",
                     "path: .spm", "Scripts/test-macos-smoke.sh", "B4APP_SMOKE_DESKTOP_WIDTH=1000",
                     "macos-smoke-results", "Tests/B4Runtime/package-lock.json", "*postgres-cache"):
            self.assertEqual(builds.count(step), 1, step)
        for path in ("AppDerivedData", "macOSSmoke/DerivedData"):
            self.assertEqual(builds.count(f".build/{path}/Build"), 2)
        for key in ("dd-apps-", "dd-macos-smoke-"):
            self.assertEqual(builds.count("key: " + key), 2)
        self.assertEqual(builds.count("if: success() && github.event_name == 'push'"), 2)
        self.assertIn("smoke: ${{ steps.smoke.outcome }}", builds)
        self.assertIn("id: smoke\n        if: ${{ !cancelled() }}", builds)
        self.assertIn("if: always()\n        uses: actions/upload-artifact@", builds)

    def test_a_push_to_main_is_never_cancelled_by_the_next(self):
        # Main's runs save the build caches at their end; a later merge must not cancel them first.
        text = (Path(__file__).resolve().parents[2] / ".github/workflows/ci.yml").read_text()
        self.assertIn("  cancel-in-progress: ${{ github.event_name != 'push' }}\n", text)

    def test_build_caches_are_saved_from_main_only(self):
        for name in ["package", "app-builds", "ios-layout"]:
            job = self.jobs[name]
            self.assertIn("python3 Scripts/restore_mtimes.py" if name == "package" else "*file-times", job, name)
            self.assertIn("uses: actions/cache/restore@", job, name)
            self.assertIn("        if: github.event_name != 'push'\n", job, name)
            self.assertIn("uses: actions/cache/save@", job, name)
            self.assertIn(
                "        if: success() && github.event_name == 'push' && github.ref == 'refs/heads/main'\n",
                job, name)
            self.assertIn("-${{ github.sha }}", job, name)
            # The timestamps are set before anything builds.
            self.assertLess(job.index("file-times"), job.index("uses: actions/cache/restore@"), name)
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
                good = dict(GITHUB_EVENT_NAME=event, APPLE="true", EXPECTED=ok,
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
                self.assertTrue(self.passes(**{**skipped, "APPLE": "false"}))
                self.assertFalse(self.passes(**{**skipped, "APPLE": ""}))
                self.assertFalse(self.passes(**{**skipped, "APPLE": "false", active: "cancelled"}))


if __name__ == "__main__":
    unittest.main()
