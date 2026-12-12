"""The settle step's CPU reading and its quiet wait, without a Simulator."""
import importlib.util
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location('settle', ROOT / 'Scripts/settle_ios_simulator.py')
settle = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(settle)
UDID = '11111111-1111-4111-8111-111111111111'
OTHER = '22222222-2222-4222-8222-222222222222'


def ps(device_seconds, other_seconds=0.0):
    """A `ps` listing: this device's launchd_sim (100) with a child (101) and grandchild (102), and
    another device's launchd_sim (200) with a busy child."""
    return '\n'.join([
        f'  100     1   0:01.00 /Library/launchd_sim /Devices/{UDID}/data/var/run/launchd_bootstrap.plist',
        f'  101   100   0:{device_seconds:05.2f} /RuntimeRoot/System/Library/SpringBoard',
        '  102   101   1-00:00:01 /RuntimeRoot/usr/libexec/xpcproxy',
        f'  200     1   0:01.00 /Library/launchd_sim /Devices/{OTHER}/data/var/run/launchd_bootstrap.plist',
        f'  201   200   0:{other_seconds:05.2f} /RuntimeRoot/System/Library/SpringBoard',
        '  300     1   0:30.00 /usr/bin/node',
    ])


class DeviceCPUTests(unittest.TestCase):
    def test_counts_the_device_and_everything_under_it_only(self):
        cpu, found = settle.device_cpu(UDID, ps(12.5, other_seconds=40))
        self.assertTrue(found)
        self.assertEqual(cpu, {100: 1.0, 101: 12.5, 102: 86401.0})

    def test_a_missing_device_is_reported(self):
        self.assertEqual(settle.device_cpu('33333333-3333-4333-8333-333333333333', ps(1)), ({}, False))


class SettleTests(unittest.TestCase):
    def run_settle(self, per_interval, **limits):
        """Run the wait with a fake clock; `per_interval` is the device's CPU seconds per 5 s step."""
        state = {'now': 0.0, 'used': 0.0, 'step': 0}

        def read():
            return ps(state['used'])

        def sleep(seconds):
            state['now'] += seconds
            state['used'] += per_interval[min(state['step'], len(per_interval) - 1)]
            state['step'] += 1

        options = dict(quiet_percent=50, quiet_seconds=20, max_seconds=240, interval=5)
        options.update(limits)
        return settle.settle(UDID, read=read, clock=lambda: state['now'], sleep=sleep, **options)

    def test_waits_until_the_device_is_quiet_for_the_whole_window(self):
        # 150% and 80% of a core, then 10%: quiet from 10 s, settled at 30 s.
        quiet, waited, samples = self.run_settle([7.5, 4.0, 0.5])
        self.assertTrue(quiet)
        self.assertEqual(waited, 30.0)
        self.assertEqual(samples[:3], [[5, 150], [10, 80], [15, 10]])

    def test_a_burst_restarts_the_quiet_window(self):
        quiet, waited, _ = self.run_settle([0.5, 0.5, 0.5, 5.0, 0.5])
        self.assertTrue(quiet)
        self.assertEqual(waited, 40.0)

    def test_gives_up_at_the_limit_without_failing(self):
        quiet, waited, samples = self.run_settle([10.0], max_seconds=30)
        self.assertFalse(quiet)
        self.assertEqual(waited, 30.0)
        self.assertEqual(len(samples), 6)

    def test_a_device_that_is_not_running_is_an_error(self):
        with self.assertRaises(ValueError):
            settle.settle(OTHER.replace('2', '4'), 50, 20, 240, 5, read=lambda: ps(0),
                          clock=lambda: 0.0, sleep=lambda s: None)


class WorkflowTests(unittest.TestCase):
    def test_the_tests_run_after_the_boot_and_the_settle(self):
        workflow = (ROOT / '.github/workflows/ci.yml').read_text()
        readiness = workflow.index('xcrun simctl bootstatus "$B4APP_LAYOUT_SIMULATOR_UDID" -b')
        settled = workflow.index('python3 Scripts/settle_ios_simulator.py --udid "$B4APP_LAYOUT_SIMULATOR_UDID"')
        tests = workflow.index('./Scripts/test-ios-layout.sh --without-building')
        self.assertLess(readiness, settled)
        self.assertLess(settled, tests)


if __name__ == '__main__':
    unittest.main()
