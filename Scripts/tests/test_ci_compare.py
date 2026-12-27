import sys
import unittest
from unittest.mock import patch
import json
import subprocess
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ci_compare
import ci_timings
from ci_timings import rows
from test_ci_timings import JOBS, run


class Windows(unittest.TestCase):
    def test_retry_belongs_to_one_run_and_skipped_work_is_free(self):
        old = rows(dict(run(), id=6), JOBS)
        first = rows(run(conclusion="failure"), JOBS)
        retry = rows(run(2, "2026-11-15T04:00:00Z"),
                     [JOBS[1], dict(JOBS[0], started_at="2026-11-15T04:00:05Z",
                                    completed_at="2026-11-15T04:00:11Z")])
        before, after = ci_compare.windows(retry + old + first, 7, 1)
        self.assertEqual(before[0]["mac"], 1720)
        self.assertEqual(after[0]["mac"], 1720)
        self.assertEqual(after[0]["linux"], 13)
        self.assertEqual(after[0]["unsuccessful"], 1727)
        self.assertEqual(after[0]["wall"], 2345)
        self.assertEqual(after[0]["attempts"], 2)

    def test_never_substitute_a_later_run_for_an_incomplete_one(self):
        obs = rows(run(conclusion=None), JOBS) + rows(dict(run(), id=8), JOBS)
        with self.assertRaises(ValueError):
            ci_compare.windows(obs, 7, 1)
        with self.assertRaises(ValueError):
            ci_compare.windows(rows(run(), JOBS), 7, 20)

    def test_queue_routes_are_distinct_even_on_one_mac(self):
        group = dict(run(), event="merge_group")
        mac = dict(JOBS[1], name="Queue Mac")
        simple = rows(group, [mac])
        layout = rows(dict(group, id=8), [dict(mac, steps=[{
            "name": "iOS navigation and banner regression tests", "conclusion": "success"}])])
        a, b = ci_compare.windows(simple + layout, 8, 1)
        self.assertNotEqual(a[0]["route"], b[0]["route"])

    def test_collect_reuses_listing_but_fetches_earlier_attempts(self):
        latest = dict(run(2, "2026-11-15T04:00:00Z"), created_at="2026-11-15T03:20:00Z")
        def response(cmd, **kwargs):
            path = cmd[-1]
            if cmd[1] == "repo":
                return subprocess.CompletedProcess(cmd, 0, stdout="owner/repo")
            if "/runs?" in path:
                payload = {"workflow_runs": [latest]}
            elif "/jobs?" in path:
                payload = {"jobs": JOBS}
            else:
                payload = run(conclusion="failure") if path.endswith("/1") else latest
            return subprocess.CompletedProcess(cmd, 0, stdout=json.dumps(payload))

        with patch("subprocess.run", side_effect=response) as api:
            observed = ci_timings.collect("ci.yml", 1)
        self.assertEqual(observed, rows(dict(run(conclusion="failure"), created_at=latest["created_at"]), JOBS) + rows(latest, JOBS))
        self.assertEqual(api.call_count, 5)

    def test_run_cancelled_without_a_job_still_occupies_a_slot(self):
        obs = rows(run(conclusion="cancelled"), [])
        self.assertEqual(ci_compare.rollup(obs)["mac"], 0)
        self.assertIsNone(ci_compare.rollup(obs)["wall"])
