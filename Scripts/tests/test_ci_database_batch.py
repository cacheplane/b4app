from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ci_database_batch as db


def log(duration, count=897, isolation=True):
    return ("Test run started.\nTest run with 1 test in 1 suite passed after 2 seconds.\n"
            "Test run started.\nSuite ActivityQueryTests started.\nSuite SessionServiceTests started.\n"
            "Suite AgentProtocolMigrationTests started.\n"
            + ("Suite TemporaryWorkspaceTests passed after 1 second.\n" if isolation else "")
            + f"Test run with {count} tests in 115 suites passed after {duration} seconds.\n"
            "Test run started.\nTest run with 3000 tests in 290 suites passed after 195 seconds.")


class BatchComparison(unittest.TestCase):
    def test_separates_warmup_and_main_actor_batches_and_keeps_regressions(self):
        sample = db.comparison({"old": log(300, 895, False)}, {"a": log(304), "b": log(308)})
        self.assertEqual(sample["seconds_saved"], -6)
        self.assertEqual(sample["runs"]["after"]["a"]["tests"], 897)

    def test_missing_failed_truncated_and_duplicate_batches_are_rejected(self):
        for invalid in ("", log(10) * 2, log(10).replace("passed after", "failed after"),
                        log(10).split("897")[0], log(10, 650), log(10, isolation=False)):
            with self.assertRaises(ValueError):
                db.comparison({"old": log(250, 895, False)}, {"new": invalid})
