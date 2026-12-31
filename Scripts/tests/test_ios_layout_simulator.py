"""Exercise real setup CLI boundaries without booting the developer's Simulators."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'Scripts/prepare_ios_layout_simulator.py'
FIRST = '11111111-1111-4111-8111-111111111111'
SECOND = '22222222-2222-4222-8222-222222222222'


def device(udid=FIRST, state='Shutdown', name='iPhone 17 Pro', available=True):
    return dict(udid=udid, state=state, name=name, isAvailable=available)


class SimulatorPreparationTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.calls = self.root / 'calls.jsonl'
        self.output = self.root / 'github-output'
        fake = self.root / 'xcrun'
        fake.write_text('''#!/usr/bin/env python3
import json, os, sys
with open(os.environ['SIM_CALLS'], 'a') as f:
    f.write(json.dumps(sys.argv[1:]) + '\\n')
if sys.argv[1:5] == ['simctl', 'list', 'devices', 'available']:
    print(os.environ['SIM_DEVICES_JSON'])
    sys.exit(int(os.environ.get('SIM_FAIL_LIST', '0')))
if sys.argv[1:3] == ['simctl', 'boot']:
    sys.exit(int(os.environ.get('SIM_FAIL_BOOT', '0')))
sys.exit(99)
''')
        fake.chmod(0o755)
        self.env = dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ['PATH'],
                        SIM_CALLS=str(self.calls))

    def run_setup(self, groups=None, *args, raw=None, **env):
        self.env.update(env)
        self.env['SIM_DEVICES_JSON'] = raw if raw is not None else json.dumps({
            'devices': groups or {'com.apple.CoreSimulator.SimRuntime.iOS-26-5': [device()]}})
        return subprocess.run([sys.executable, str(SCRIPT), '--github-output', str(self.output), *args],
                              env=self.env, capture_output=True, text=True, timeout=10)

    def recorded_calls(self):
        return [json.loads(line) for line in self.calls.read_text().splitlines()]

    def test_shutdown_device_boots_once_and_hands_off_exact_destination(self):
        result = self.run_setup()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.recorded_calls(), [
            ['simctl', 'list', 'devices', 'available', '--json'], ['simctl', 'boot', FIRST]])
        self.assertEqual(self.output.read_text(),
                         f'udid={FIRST}\ndestination=platform=iOS Simulator,id={FIRST}\n')

    def test_default_policy_prefers_booted_eligible_iphone_without_boot(self):
        groups = {
            'com.apple.CoreSimulator.SimRuntime.iOS-25-0': [device(state='Booted')],
            'com.apple.CoreSimulator.SimRuntime.iOS-26-5': [
                device(name='iPad Pro', state='Booted'), device(available=False, state='Booted'),
                device(), device(SECOND, state='Booted')],
        }
        result = self.run_setup(groups)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.recorded_calls()), 1)
        self.assertIn(f'udid={SECOND}\n', self.output.read_text())

    def test_local_override_does_not_boot_or_use_owners_booted_device(self):
        result = self.run_setup({'com.apple.CoreSimulator.SimRuntime.iOS-26-5': [
            device(state='Booted'), device(SECOND)]}, '--udid', SECOND)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.recorded_calls()[-1], ['simctl', 'boot', SECOND])
        self.assertIn(f'udid={SECOND}\n', self.output.read_text())
        self.assertNotIn(FIRST, self.output.read_text())

    def test_missing_override_never_falls_back_to_owner_device(self):
        result = self.run_setup(None, '--udid', SECOND)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.output.exists())
        self.assertEqual(len(self.recorded_calls()), 1)

    def test_blank_override_never_falls_back_to_default_device(self):
        result = self.run_setup(None, '--udid', '')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.output.exists())
        self.assertEqual(len(self.recorded_calls()), 1)

    def test_no_eligible_device_fails_without_boot_or_handoff(self):
        result = self.run_setup({'com.apple.CoreSimulator.SimRuntime.iOS-25-0': [device()]})
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.output.exists())
        self.assertEqual(len(self.recorded_calls()), 1)

    def test_list_failure_propagates_without_boot_or_handoff(self):
        result = self.run_setup(SIM_FAIL_LIST='17')
        self.assertEqual(result.returncode, 17)
        self.assertFalse(self.output.exists())
        self.assertEqual(len(self.recorded_calls()), 1)

    def test_boot_failure_propagates_without_handoff(self):
        result = self.run_setup(SIM_FAIL_BOOT='23')
        self.assertEqual(result.returncode, 23)
        self.assertFalse(self.output.exists())
        self.assertEqual(len(self.recorded_calls()), 2)

    def test_malformed_inventory_uuid_and_unexpected_state_fail_closed(self):
        bad_inputs = [
            '{', '{}', '{"devices": []}',
            json.dumps({'devices': {'com.apple.CoreSimulator.SimRuntime.iOS-26-5': [
                device(udid=FIRST + '\ndestination=other')]}}),
            json.dumps({'devices': {'com.apple.CoreSimulator.SimRuntime.iOS-26-5': [
                device(state='Booting')]}}),
        ]
        for raw in bad_inputs:
            with self.subTest(raw=raw):
                result = self.run_setup(raw=raw)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.output.exists())
        self.assertTrue(all(c[1] == 'list' for c in self.recorded_calls()))

    def test_list_and_boot_timeouts_fail_without_output_or_retry(self):
        spec = importlib.util.spec_from_file_location('simulator_setup', SCRIPT)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        inventory = json.dumps({'devices': {'com.apple.CoreSimulator.SimRuntime.iOS-26-5': [device()]}})
        listed = subprocess.CompletedProcess([], 0, stdout=inventory)
        for responses in [[subprocess.TimeoutExpired('xcrun', 60)],
                          [listed, subprocess.TimeoutExpired('xcrun', 60)]]:
            with self.subTest(stage=len(responses)), mock.patch.object(
                    module.subprocess, 'run', side_effect=responses) as run:
                self.assertEqual(module.main(['--github-output', str(self.output)]), 124)
                self.assertEqual(run.call_count, len(responses))
                self.assertEqual([c.kwargs['timeout'] for c in run.call_args_list], [300, 60][:len(responses)])
                self.assertFalse(self.output.exists())


class LayoutTraceTests(unittest.TestCase):
    def setUp(self):
        script = ROOT / 'Scripts/collect_layout_trace.py'
        spec = importlib.util.spec_from_file_location('collect_layout_trace', script)
        self.trace = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.trace)
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.log = Path(directory.name) / 'layout-trace.log'

    def test_both_routes_reserve_upload_time_without_changing_the_job_limit(self):
        for minutes in (90, 120):
            deadline = 1000 + minutes * 60
            self.assertEqual(self.trace.trace_seconds(1000, minutes, deadline - 300), 60)
            self.assertEqual(self.trace.trace_seconds(1000, minutes, deadline - 140), 20)
            self.assertEqual(self.trace.trace_seconds(1000, minutes, deadline - 100), 0)
        with mock.patch.object(self.trace.subprocess, 'run') as run, mock.patch('builtins.print') as warn:
            self.trace.collect(FIRST, self.log, 0)
            run.assert_not_called()
            self.assertIn('::warning::Skipping', warn.call_args.args[0])

    def test_trace_timeout_or_failure_preserves_partial_output_and_warns_without_retrying(self):
        for error in (subprocess.TimeoutExpired('xcrun', 20), subprocess.CalledProcessError(1, 'xcrun')):
            def stall(command, *, stdout, timeout, check):
                self.assertEqual(command[:6], ['xcrun', 'simctl', 'spawn', FIRST, 'log', 'show'])
                self.assertIn('process == "WorkspaceLayoutHarness" AND eventMessage CONTAINS "LAYOUT-TRACE"', command)
                self.assertEqual(timeout, 20)
                self.assertTrue(check)
                stdout.write(b'partial log')
                raise error

            with self.subTest(error=error), mock.patch.object(self.trace.subprocess, 'run', side_effect=stall) as run, \
                    mock.patch('builtins.print') as warn:
                self.trace.collect(FIRST, self.log, 20)
                run.assert_called_once()
                self.assertEqual(self.log.read_bytes(), b'partial log')
                self.assertIn('::warning::', warn.call_args.args[0])


class SimulatorWorkflowTests(unittest.TestCase):
    def test_actual_ui_shell_body_stops_before_tests_when_readiness_fails(self):
        workflow = (ROOT / '.github/workflows/ci.yml').read_text()
        step = workflow.split('        name: iOS navigation and banner regression tests\n', 1)[1]
        step = step.split("      - &layout-trace", 1)[0]
        body = textwrap.dedent(step.split('        run: |\n', 1)[1])
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'Scripts').mkdir()
            helper = Path('Scripts/wait_layout_boot.py')
            (root / helper).write_text((ROOT / helper).read_text())
            fake = root / 'xcrun'
            fake.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$SIM_CALLS"\nexit "$SIM_FAIL_STATUS"\n')
            fake.chmod(0o755)
            wrapper = root / 'Scripts/test-ios-layout.sh'
            wrapper.write_text('#!/bin/sh\nprintf "%s\\n" "$B4APP_LAYOUT_DESTINATION" > ran-tests\n')
            wrapper.chmod(0o755)
            reporter = Path('Scripts/ci_resources.py')
            (root / reporter).write_text((ROOT / reporter).read_text())
            for status in [0, 29]:
                with self.subTest(readiness_exit=status):
                    marker = root / 'ran-tests'
                    marker.unlink(missing_ok=True)
                    (root / 'calls').unlink(missing_ok=True)
                    destination = f'platform=iOS Simulator,id={FIRST}'
                    env = dict(os.environ, PATH=str(root) + os.pathsep + os.environ['PATH'],
                               SIM_CALLS=str(root / 'calls'), SIM_FAIL_STATUS=str(status),
                               B4APP_LAYOUT_SIMULATOR_UDID=FIRST, B4APP_LAYOUT_DESTINATION=destination)
                    result = subprocess.run(['bash', '-c', body], cwd=root, env=env,
                                            capture_output=True, text=True, timeout=10)
                    self.assertEqual(result.returncode, status, result.stderr)
                    calls = (root / 'calls').read_text().splitlines()
                    self.assertEqual(calls[0], f'simctl bootstatus {FIRST} -b')
                    if status == 0:
                        # One launch of the harness after the boot and before the tests (D-283).
                        self.assertEqual([c.split()[1] for c in calls[1:]], ['install', 'launch', 'terminate'])
                    else:
                        self.assertEqual(len(calls), 1)
                    self.assertEqual(marker.exists(), status == 0)
                    if status == 0:
                        self.assertEqual(marker.read_text().strip(), destination)

    def test_ci_layout_build_skips_only_indexing_and_runs_the_full_bundle(self):
        workflow = (ROOT / '.github/workflows/ci.yml').read_text()
        layout = workflow.split('      - &build-layout\n')[1].split('      - &layout-trace\n')[0]
        build, run = layout.split('      - &layout-tests\n')
        self.assertIn('--build-only -clonedSourcePackagesDirPath .spm COMPILER_INDEX_STORE_ENABLE=NO', build)
        self.assertIn('--without-building', run)
        self.assertIn('-retry-tests-on-failure -test-iterations 2', run)
        self.assertNotRegex(layout, r'-(only|skip)-testing')

    def test_the_build_overlaps_the_boot_and_readiness_precedes_the_tests(self):
        # The harness builds while the Simulator boots
        # (build-for-testing never touches the device); the tests wait for the boot, then run what
        # was built.
        workflow = (ROOT / '.github/workflows/ci.yml').read_text()
        job = workflow.index('\n  ios-layout:')
        setup = workflow.index('python3 Scripts/prepare_ios_layout_simulator.py')
        build = workflow.index('./Scripts/test-ios-layout.sh --build-only -clonedSourcePackagesDirPath .spm')
        readiness = workflow.index('python3 Scripts/wait_layout_boot.py "$B4APP_LAYOUT_SIMULATOR_UDID"')
        wrapper = workflow.index('./Scripts/test-ios-layout.sh --without-building -clonedSourcePackagesDirPath .spm')
        self.assertLess(job, setup)
        self.assertLess(setup, build)
        self.assertLess(build, readiness)
        self.assertLess(readiness, wrapper)
        self.assertLess(wrapper, workflow.index('\n  hub:'))
        self.assertIn('B4APP_LAYOUT_SIMULATOR_UDID: ${{ steps.simulator.outputs.udid }}', workflow)
        self.assertIn('B4APP_LAYOUT_DESTINATION: ${{ steps.simulator.outputs.destination }}', workflow)
        self.assertIn('set -euo pipefail\n          python3 Scripts/wait_layout_boot.py', workflow)
        self.assertIn('timeout-minutes: 120', workflow[job:setup])

    def test_every_layout_test_launches_without_xcodes_copy_of_the_log(self):
        # `launch()` alone has the fixture app write every log line to stderr as well, on the thread
        # that answers XCTest (D-423).
        plain = []
        for path in sorted((ROOT / 'Tests/iOSLayout/UITests').glob('*.swift')):
            for number, line in enumerate(path.read_text().splitlines(), 1):
                if '.launch()' in line.split('//')[0]:
                    plain.append(f'{path.name}:{number}')
        self.assertEqual(plain, [], 'Use launchQuietly() (Waits.swift)')

    def test_the_wrapper_builds_and_tests_in_separate_runs(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'Scripts').mkdir()
            wrapper = root / 'Scripts/test-ios-layout.sh'
            wrapper.write_text((ROOT / 'Scripts/test-ios-layout.sh').read_text())
            reporter = Path('Scripts/ios_layout_results.py')
            (root / reporter).write_text((ROOT / reporter).read_text())
            wrapper.chmod(0o755)
            (root / 'Package.resolved').write_text('{"pins": [], "version": 3}\n')
            bin_dir = root / 'bin'
            bin_dir.mkdir()
            for name, body in {
                'xcodegen': 'exit 0',
                'xcodebuild': 'printf "%s\\n" "$*" >> "$CALLS"; for a; do [ "$prev" = -resultBundlePath ] && mkdir -p "$a"; prev=$a; done',
                'xcrun': """case "$*" in
                    simctl*) echo simctl >> "$CALLS"; exit 1;;
                    *"test-results tests"*) printf "%s" "$TESTS";;
                    *) echo "$SUMMARY";;
                esac""",
            }.items():
                (bin_dir / name).write_text('#!/bin/sh\n' + body + '\n')
                (bin_dir / name).chmod(0o755)
            env = dict(os.environ, PATH=str(bin_dir) + os.pathsep + os.environ['PATH'],
                       CALLS=str(root / 'calls'), B4APP_LAYOUT_DESTINATION=f'platform=iOS Simulator,id={FIRST}')
            summary = dict(totalTestCount=1, passedTests=1, skippedTests=0, failedTests=0,
                           expectedFailures=0, testFailures=[], result='Passed')
            case = dict(nodeType='Test Case', result='Passed', name='testGesture()')
            suite = dict(nodeType='Test Suite', result='Passed', name='Gestures', children=[case])
            output = root / 'github-output'
            env.update(GITHUB_OUTPUT=str(output), GITHUB_ACTIONS='true', SUMMARY=json.dumps(summary),
                       TESTS=json.dumps(dict(testNodes=[suite])))
            for mode, action, verifies in [('--build-only', 'build-for-testing', False),
                                           ('--without-building', 'test-without-building', True)]:
                with self.subTest(mode=mode):
                    (root / 'calls').unlink(missing_ok=True)
                    result = subprocess.run([str(wrapper), mode, '-clonedSourcePackagesDirPath', '.spm'],
                                            cwd=root, env=env, capture_output=True, text=True, timeout=20)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    calls = (root / 'calls').read_text().splitlines()
                    self.assertEqual(len(calls), 1, calls)
                    self.assertTrue(calls[0].startswith(action + ' '), calls[0])
                    self.assertNotIn(mode, calls[0])
                    self.assertIn('-clonedSourcePackagesDirPath .spm', calls[0])
                    # The generated project carries the package's pins, so neither run resolves the
                    # package graph afresh (three minutes beside a booting Simulator, run 44198847451).
                    self.assertIn('-disableAutomaticPackageResolution', calls[0])
                    pins = root / ('.build/iOSLayout/WorkspaceLayout.xcodeproj/project.xcworkspace'
                                   '/xcshareddata/swiftpm/Package.resolved')
                    self.assertEqual(pins.read_text(), (root / 'Package.resolved').read_text())
                    self.assertEqual('-resultBundlePath' in calls[0], verifies)
                    self.assertEqual('totalTestCount' in result.stdout, verifies)
                    self.assertEqual(output.exists(), verifies)
                    if verifies:
                        self.assertIn(f'-destination platform=iOS Simulator,id={FIRST}', calls[0])
                    else:
                        # The build names no device, so it never waits on a booting Simulator, and it
                        # builds arm64 alone, as a build for one Apple silicon Simulator would. It is
                        # verbose, so the log shows where its time goes.
                        self.assertIn('-destination generic/platform=iOS Simulator', calls[0])
                        self.assertIn('ARCHS=arm64', calls[0])
                        self.assertNotIn('-quiet', calls[0])
                        self.assertNotIn('simctl', calls)

            self.assertEqual(output.read_text(), 'clean=true\n')
            for label, counts, cases in [
                ('retry', summary, [dict(case, children=[dict(nodeType='Repetition', result='Failed'),
                                                        dict(nodeType='Repetition', result='Passed')])]),
                ('skip', dict(summary, passedTests=0, skippedTests=1), [dict(case, result='Skipped')]),
                ('reason', dict(summary, passedTests=0, skippedTests=1), [
                    dict(case, result='Skipped', children=[dict(nodeType='Repetition', children=[
                        dict(nodeType='Failure Message', name='  late\n  frame ')])])]),
                ('missing', summary, []),
                ('inconsistent', dict(summary, totalTestCount=2, passedTests=2), [case]),
            ]:
                with self.subTest(label=label):
                    output.unlink(missing_ok=True)
                    env.update(SUMMARY=json.dumps(counts), TESTS=json.dumps(dict(testNodes=[dict(suite, children=cases)])))
                    result = subprocess.run([str(wrapper), '--without-building'], cwd=root, env=env,
                                            capture_output=True, text=True, timeout=20)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertFalse(output.exists())
                    if label == 'reason':
                        self.assertIn('Gestures/testGesture(): late frame', result.stdout)
                    if label == 'skip':
                        self.assertIn('::warning::Skipped, neither passed nor failed: Gestures/testGesture()', result.stdout)

    def test_trace_skips_clean_runs_and_cancelled_prs(self):
        workflow = (ROOT / '.github/workflows/ci.yml').read_text()
        trace = workflow.split('      - &layout-trace\n')[1].split('      - &upload-layout')[0]
        self.assertIn("steps.layout-tests.outcome != 'success' || steps.layout-tests.outputs.clean != 'true'", trace)
        self.assertIn("MAC_SETUP_STARTED: ${{ steps.select-xcode.outputs.started }}", trace)
        self.assertIn("MAC_JOB_MINUTES: '120'", trace)
        self.assertIn('python3 Scripts/collect_layout_trace.py "$B4APP_LAYOUT_SIMULATOR_UDID"', trace)
        self.assertIn("(github.event_name != 'pull_request' || !cancelled()) && "
                      "needs.scope.outputs.layout != 'false' && steps.simulator.outputs.udid != ''", trace)
        upload = workflow.split('      - &upload-layout\n')[1].split('      - name:')[0]
        self.assertIn('compression-level: 0', upload)
        self.assertIn('.build/iOSLayout/Results-*.xcresult', upload)
        self.assertIn('.build/iOSLayout/layout-trace.log', upload)

    def test_one_layout_job_and_the_required_check_needs_it(self):
        workflow = (ROOT / '.github/workflows/ci.yml').read_text()
        job = workflow[workflow.index('\n  ios-layout:'):workflow.index('\n  ios-layout-result:')]
        self.assertIn('name: iOS layout tests\n', job)
        self.assertNotIn('matrix', job)
        self.assertNotIn('B4APP_LAYOUT_SHARD', job)
        self.assertNotIn('B4APP_LAYOUT_EXPECTED', job)
        result = workflow[workflow.index('\n  ios-layout-result:'):workflow.index('\n  hub:')]
        # The name the branch protection requires, on a job that cannot be skipped.
        self.assertIn('name: iOS navigation and banner regression tests\n', result)
        self.assertIn('needs: [scope, ios-layout, queue-mac]\n', result)
        self.assertIn('if: always()\n', result)
        self.assertIn('run: *apple-gate', result)
        self.assertIn('needs.ios-layout.outputs.layout-tests', result)
        self.assertIn('needs.queue-mac.outputs.layout-tests', result)

if __name__ == '__main__':
    unittest.main()
