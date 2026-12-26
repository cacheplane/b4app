"""Only the same attempt's terminal Linux failures can end a queue worker early."""
from pathlib import Path
import json
import os
import subprocess
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ci_queue_checkpoint as checkpoint  # noqa: E402


class QueueCheckpointTests(unittest.TestCase):
    def setUp(self):
        output = patch('sys.stdout')
        output.start()
        self.addCleanup(output.stop)
        env = dict(GITHUB_RUN_ID="17", GITHUB_RUN_ATTEMPT="2", GITHUB_SHA="abc",
                   GITHUB_REPOSITORY="example/app", GITHUB_EVENT_NAME="merge_group")
        patcher = patch.dict(os.environ, env)
        patcher.start()
        self.addCleanup(patcher.stop)
        api = patch.object(subprocess, 'check_output')
        self.api = api.start()
        self.addCleanup(api.stop)
        self.job = dict(name='Hub (Rust)', run_id=17, run_attempt=2, head_sha='abc',
                        status='completed', conclusion='failure')

    def check(self, **changes):
        self.api.return_value = json.dumps({"jobs": [{**self.job, **changes}]})
        return checkpoint.main()

    def test_only_confirmed_failures(self):
        for name in ['Hub (Rust)', 'B4 runtime integration (aimock)', 'Workflow and shell lint']:
            self.assertEqual(self.check(name=name), 1)
        self.assertEqual(self.check(conclusion='timed_out'), 1)
        self.assertIn('repos/example/app/actions/runs/17/attempts/2/jobs?per_page=100',
                      self.api.call_args.args[0])
        for changes in [dict(status='in_progress'), dict(name='Queue Mac'), dict(run_id=18),
                        dict(run_attempt=1), dict(head_sha='other'), dict(name='Hub checks')]:
            self.assertEqual(self.check(**changes), 0)
        for conclusion in ['cancelled', 'skipped', 'success', None]:
            self.assertEqual(self.check(conclusion=conclusion), 0)

    def test_inconclusive_api_cannot_skip_work(self):
        for body in ['{', '{}', '{"jobs":null}', '{"jobs":[null]}']:
            self.api.return_value = body
            self.assertEqual(checkpoint.main(), 0)
        for error in [OSError(), subprocess.TimeoutExpired('gh', 10), subprocess.CalledProcessError(1, 'gh')]:
            self.api.side_effect = error
            self.assertEqual(checkpoint.main(), 0)

    def test_never_checks_other_events(self):
        for event in ['pull_request', 'push']:
            with patch.dict(os.environ, GITHUB_EVENT_NAME=event):
                self.assertEqual(checkpoint.main(), 0)
        self.api.assert_not_called()
