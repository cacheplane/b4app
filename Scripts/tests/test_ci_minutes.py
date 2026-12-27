from pathlib import Path
import subprocess
import unittest

WORKFLOW = Path(__file__).resolve().parents[2] / ".github/workflows/ci-minutes.yml"


class RunnerMinutes(unittest.TestCase):
    def test_jq_from_workflow_skips_reused_and_unassigned_jobs(self):
        text = WORKFLOW.read_text()
        query = text.split('jq -er --arg start "$STARTED" \'', 1)[1].split("' >", 1)[0]
        result = subprocess.run(["jq", "-er", "--arg", "start", "2026-01-01T00:01:00Z", query],
                                input='''[{"jobs":[
          {"runner_name":"mac","labels":["macos-26"],"conclusion":"failure",
           "started_at":"2026-01-01T00:01:10Z","completed_at":"2026-01-01T00:02:40Z"},
          {"runner_name":"old","labels":["macos-26"],"conclusion":"success",
           "started_at":"2026-01-01T00:00:00Z","completed_at":"2026-01-01T00:00:50Z"},
          {"runner_name":null,"labels":["macos-26"],"conclusion":"cancelled",
           "started_at":"2026-01-01T00:01:00Z","completed_at":"2026-01-01T00:01:20Z"}]},
          {"jobs":[{"runner_name":"linux","labels":["ubuntu-latest"],"conclusion":"success",
           "started_at":"2026-01-01T00:01:10Z","completed_at":"2026-01-01T00:02:10Z"}]}]''',
                                check=True, capture_output=True, text=True)
        self.assertIn("| macOS | 1.5 |", result.stdout)
        self.assertIn("| Linux | 1 |", result.stdout)
        self.assertIn("| Total | 2.5 |", result.stdout)
