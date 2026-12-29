"""Stale PRs fail their checks, ambiguous evidence never suppresses a build."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ci_pr_checkpoint as checkpoint  # noqa: E402


class HeadTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.output = Path(temp.name) / "output"
        env = dict(GITHUB_EVENT_NAME="pull_request", GITHUB_REPOSITORY="owner/repo",
                   GITHUB_OUTPUT=str(self.output), GITHUB_SHA="b"*40, PR_NUMBER="47",
                   PR_HEAD="a"*40, PR_UPDATED="2026-12-28T10:00:00Z")
        for stub in (patch.dict(os.environ, env), patch("sys.stdout")):
            stub.start()
            self.addCleanup(stub.stop)
        api = patch.object(subprocess, "check_output")
        self.api = api.start()
        self.addCleanup(api.stop)
        self.moved = dict(number=47, state="open", head=dict(sha="c"*40), updated_at="2026-12-28T10:01:00Z")

    def test_replacement_fails_before_scope_and_reports_why(self):
        self.api.return_value = json.dumps(self.moved)
        self.assertEqual(checkpoint.main(), 1)
        self.assertEqual(self.output.read_text(), "superseded=true\n")
        self.assertEqual(self.api.call_args.args[0], ["gh", "api", "repos/owner/repo/pulls/47"])

    def test_compare_the_event_head_not_the_synthetic_merge(self):
        for changes in (dict(head=dict(sha="a"*40)), dict(number=48), dict(state="closed"),
                        dict(updated_at="2026-12-28T10:00:00Z"), dict(updated_at="2026-12-27T23:59:00Z"),
                        dict(updated_at="bad"), dict(errors=[]), dict(head=None), dict(head=dict(sha="x"*40))):
            self.api.return_value = json.dumps({**self.moved, **changes})
            self.assertEqual(checkpoint.main(), 0, changes)
        self.assertFalse(self.output.exists())

    def test_invalid_events_do_not_query_github(self):
        for changes in (dict(GITHUB_EVENT_NAME="merge_group"), dict(GITHUB_EVENT_NAME="push"),
                        dict(PR_NUMBER="../"), dict(PR_HEAD="abc"), dict(PR_UPDATED="")):
            with patch.dict(os.environ, changes):
                self.assertEqual(checkpoint.main(), 0)
        self.api.assert_not_called()

    def test_inconclusive_api_keeps_coverage(self):
        for body in ("{", "null", "[]", "{}"):
            self.api.return_value = body
            self.assertEqual(checkpoint.main(), 0)
        for error in (OSError(), subprocess.TimeoutExpired("gh", 5), subprocess.CalledProcessError(1, "gh")):
            self.api.side_effect = error
            self.assertEqual(checkpoint.main(), 0)
        self.assertFalse(self.output.exists())
