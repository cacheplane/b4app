import subprocess
from unittest.mock import patch
import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from wait_layout_boot import wait_ready

DEVICE = "aa111111-1111-1111-1111-111111111111"


class BootTests(unittest.TestCase):
    def test_ready_needs_one_check(self):
        with patch("subprocess.run") as run:
            wait_ready(DEVICE)
        run.assert_called_once_with(["xcrun", "simctl", "bootstatus", DEVICE, "-b"], check=True, timeout=600)

    def test_stall_restarts_the_same_device_once(self):
        with patch("subprocess.run", side_effect=[subprocess.TimeoutExpired("boot", 600), None, None]) as run:
            wait_ready(DEVICE)
        self.assertEqual([c.args[0][2:4] for c in run.call_args_list],
                         [["bootstatus", DEVICE], ["shutdown", DEVICE], ["bootstatus", DEVICE]])

    def test_repeated_stalls_and_device_errors_still_fail(self):
        timeout = subprocess.TimeoutExpired("boot", 600)
        with patch("subprocess.run", side_effect=[timeout, None, timeout]) as run:
            with self.assertRaises(subprocess.TimeoutExpired):
                wait_ready(DEVICE)
            self.assertEqual(run.call_count, 3)
        with patch("subprocess.run", side_effect=subprocess.CalledProcessError(1, "boot")) as run:
            with self.assertRaises(subprocess.CalledProcessError):
                wait_ready(DEVICE)
            self.assertEqual(run.call_count, 1)

    def test_never_restart_a_collection_of_devices(self):
        with patch("subprocess.run") as run:
            for value in ["all", "booted", "", "unknown"]:
                with self.assertRaises(ValueError):
                    wait_ready(value)
            run.assert_not_called()
