"""CI re-runs a run's jobs only when GitHub never gave them a runner, and nothing else failed."""
from pathlib import Path
import re
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ci_runner_retry import GATES, classify, decide  # noqa: E402

CI = Path(__file__).resolve().parents[2] / ".github/workflows/ci.yml"
LOST = [{"annotation_level": "failure",
         "message": "The job was not acquired by Runner of type hosted even after multiple attempts"},
        {"annotation_level": "notice",
         "message": "Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times."}]
TIMEOUT = [{"annotation_level": "failure", "message": "The job has exceeded the maximum execution time of 30m0s"}]
SHA = "a" * 40


def job(id, name, conclusion="success", runner="GitHub Actions 1"):
    return {"id": id, "name": name, "conclusion": conclusion, "runner_name": runner}


def ci_jobs(**changes):
    """The jobs of one CI attempt on a pull request, all passed unless `changes` says otherwise."""
    names = ["Change scope", "Workflow and shell lint", "Hub (Rust)", "B4 runtime integration (aimock)",
             "Package build and tests", "App builds", "iOS layout tests", "macOS recovery smoke tests",
             "macOS and iOS app builds", "iOS navigation and banner regression tests"]
    jobs = []
    for id, name in enumerate(names, 1):
        conclusion, runner = changes.get(name, ("success", "GitHub Actions 1"))
        jobs.append(job(id, name, conclusion, runner))
    return jobs


def run(event="pull_request", attempt=1, conclusion="failure", branch="feature"):
    return {"id": 1, "run_attempt": attempt, "event": event, "status": "completed",
            "conclusion": conclusion, "head_branch": branch, "head_sha": SHA,
            "repository": {"full_name": "o/r"}, "head_repository": {"full_name": "o/r"}}


def notes(jobs, **by_name):
    return {j["id"]: by_name.get(j["name"], []) for j in jobs}


class RetryTests(unittest.TestCase):
    def test_two_lost_jobs_and_nothing_else_are_re_run(self):
        # Run 50154793939, attempt 1 (pull request #346).
        jobs = ci_jobs(**{"Package build and tests": ("cancelled", ""),
                          "macOS recovery smoke tests": ("cancelled", "")})
        decision = decide(run(), jobs, notes(jobs, **{"Package build and tests": LOST,
                                                      "macOS recovery smoke tests": LOST}), SHA)
        self.assertEqual(decision["action"], "rerun")
        self.assertEqual(decision["lost"], ["Package build and tests", "macOS recovery smoke tests"])

    def test_a_gate_that_failed_only_for_a_lost_job_is_re_run_with_it(self):
        # Run 50127827716 on main: LAYOUT was `abandoned`.
        jobs = ci_jobs(**{"iOS layout tests": ("cancelled", ""),
                          "iOS navigation and banner regression tests": ("failure", "GitHub Actions 2")})
        decision = decide(run("push", branch="main"), jobs, notes(jobs, **{"iOS layout tests": LOST}), SHA)
        self.assertEqual(decision["action"], "rerun")
        self.assertEqual(decision["gates"], ["iOS navigation and banner regression tests"])

    def test_a_real_failure_beside_a_loss_is_never_re_run(self):
        # Run 49938047084 on main: App builds was lost, and the layout tests timed out on a runner.
        jobs = ci_jobs(**{"App builds": ("cancelled", ""),
                          "macOS and iOS app builds": ("failure", "GitHub Actions 2"),
                          "iOS layout tests": ("cancelled", "GitHub Actions 3"),
                          "iOS navigation and banner regression tests": ("failure", "GitHub Actions 4")})
        decision = decide(run("push", branch="main"), jobs,
                          notes(jobs, **{"App builds": LOST, "iOS layout tests": TIMEOUT}), SHA)
        self.assertEqual(decision["action"], "none")
        self.assertEqual(decision["gates"], ["macOS and iOS app builds"])
        self.assertEqual(decision["other"], ["iOS layout tests (cancelled)",
                                             "iOS navigation and banner regression tests (failure)"])

    def test_a_failed_test_job_is_never_re_run(self):
        jobs = ci_jobs(**{"Package build and tests": ("failure", "GitHub Actions 2")})
        self.assertEqual(decide(run(), jobs, notes(jobs), SHA)["action"], "none")

    def test_a_gate_whose_job_passed_is_a_real_failure(self):
        jobs = ci_jobs(**{"App builds": ("cancelled", ""), "macOS and iOS app builds": ("failure", "x")})
        lost, gates, other = classify(jobs, notes(jobs, **{"App builds": LOST}))
        self.assertEqual([j["name"] for j in gates], ["macOS and iOS app builds"])
        jobs = ci_jobs(**{"Package build and tests": ("cancelled", ""),
                          "macOS and iOS app builds": ("failure", "x")})
        lost, gates, other = classify(jobs, notes(jobs, **{"Package build and tests": LOST}))
        self.assertEqual([j["name"] for j in other], ["macOS and iOS app builds"])

    def test_a_runnerless_job_without_the_annotation_is_not_a_loss(self):
        # A newer push cancels the older run before its macOS jobs get runners.
        jobs = ci_jobs(**{"Package build and tests": ("cancelled", "")})
        decision = decide(run(conclusion="cancelled"), jobs, notes(jobs), SHA)
        self.assertEqual((decision["action"], decision["reason"]), ("none", "no job lost its runner"))

    def test_only_the_first_attempt_is_re_run(self):
        jobs = ci_jobs(**{"App builds": ("cancelled", "")})
        decision = decide(run(attempt=2), jobs, notes(jobs, **{"App builds": LOST}), SHA)
        self.assertEqual(decision["action"], "none")

    def test_a_run_its_branch_has_left_is_not_re_run(self):
        jobs = ci_jobs(**{"App builds": ("cancelled", ""), "macOS and iOS app builds": ("failure", "x")})
        annotations = notes(jobs, **{"App builds": LOST})
        self.assertEqual(decide(run(), jobs, annotations, "b" * 40)["action"], "none")
        self.assertEqual(decide(run(), jobs, annotations, None)["action"], "none")

    def test_a_fork_is_not_re_run(self):
        forked = run()
        forked["head_repository"] = {"full_name": "someone/r"}
        jobs = ci_jobs(**{"App builds": ("cancelled", ""), "macOS and iOS app builds": ("failure", "x")})
        self.assertEqual(decide(forked, jobs, notes(jobs, **{"App builds": LOST}), SHA)["action"], "none")

    def test_a_merge_group_that_lost_runners_comments_on_its_pull_request(self):
        # Run 49920607491: #340 left the queue.
        jobs = ci_jobs(**{"Package build and tests": ("cancelled", "")})
        group = run("merge_group", branch="gh-readonly-queue/main/pr-340-68b770abfeac3110fab0468cc6b651343fb08d31")
        decision = decide(group, jobs, notes(jobs, **{"Package build and tests": LOST}), None)
        self.assertEqual((decision["action"], decision["pull_request"]), ("comment", 340))

    def test_a_passed_or_unfinished_run_is_left_alone(self):
        self.assertEqual(decide(run(conclusion="success"), ci_jobs(), {}, SHA)["action"], "none")
        unfinished = run()
        unfinished["status"] = "in_progress"
        self.assertEqual(decide(unfinished, ci_jobs(), {}, SHA)["action"], "none")

    def test_the_gates_match_ci_yml(self):
        # A gate is a job that runs `if: always()` and checks jobs other than the scope job.
        jobs = {}
        for block in re.split(r"\n  (?=[a-z][a-z0-9-]*:\n)", CI.read_text().split("\njobs:\n", 1)[1]):
            key = block.split(":", 1)[0].strip()
            name = re.search(r"^    name: (.+)$", block, re.M)
            needs = re.search(r"^    needs: (.+)$", block, re.M)
            always = re.search(r"^    if: always\(\)$", block, re.M) is not None
            jobs[key] = (name.group(1) if name else key, always,
                         [n.strip() for n in needs.group(1).strip("[]").split(",")] if needs else [])
        gates = {name: sorted(jobs[n][0] for n in needs if n != "scope")
                 for name, always, needs in jobs.values() if always and set(needs) - {"scope"}}
        self.assertEqual(gates, {name: sorted(checked) for name, checked in GATES.items()})

if __name__ == "__main__":
    unittest.main()
