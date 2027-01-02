"""Run the Swift test driver against a recording executable."""
from pathlib import Path
import os
import re
import subprocess
import tempfile
import unittest

DRIVER = Path(__file__).resolve().parents[1] / 'test-swift.sh'


class SwiftBatchTests(unittest.TestCase):
    def drive(self, *args, **extra):
        with tempfile.TemporaryDirectory() as directory:
            swift = Path(directory) / 'swift'
            swift.write_text("""#!/bin/sh
echo "${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-default} ${B4APP_TIMING:-0} $*"
case "$*" in *"$FAIL_ON"*) exit 1;; esac
""")
            swift.chmod(0o755)
            env = dict(PATH=directory + os.pathsep + os.environ['PATH'], FAIL_ON='never')
            result = subprocess.run(['bash', str(DRIVER), *args], env={**env, **extra},
                                    capture_output=True, text=True)
            return result.returncode, result.stdout.splitlines()

    def test_focused_run_builds_once_with_limits(self):
        self.assertEqual(self.drive('--filter', 'One|Two'),
                         (0, ['2 0 test -j 2 --filter One|Two']))
        self.assertEqual(self.drive('--filter', 'One', B4APP_TEST_JOBS='1'),
                         (0, ['1 0 test -j 1 --filter One']))

    def test_full_local_run_and_ci_use_identical_suite_filters(self):
        status, local = self.drive()
        self.assertEqual(status, 0)
        status, ci = self.drive('--ci')
        self.assertEqual(status, 0)
        self.assertEqual(len(local), 6)
        self.assertEqual(len(ci), 7)
        self.assertTrue(local[0].startswith('2 0 test -j 2 --filter '))
        self.assertEqual([line.split(' --', 1)[1].removeprefix('skip-build --') for line in local],
                         [line.split(' --skip-build --')[1] for line in ci[:6]])
        self.assertEqual([line.split()[0] for line in ci], ['8', '4', '1', '1', '2', '4', 'default'])
        self.assertTrue(ci[6].endswith(
            ' 1 test --skip-build --filter ParserTimingTests|CodeColouringTimingTests|TranscriptGrowthTimingTests'), ci[6])
        self.assertIn('CoordinatorTests', local[0])
        self.assertIn('SessionDiscoveryTests', local[1])
        self.assertTrue(local[2].endswith(r'--filter ^WorkspaceUITests\.(ThreadCardViewTests|TranscriptWorkTests)/'))
        self.assertIn('--skip ', local[5])
        self.assertTrue(all(line.startswith('2 0 test --skip-build ') for line in (local[1], local[4], local[5])))

    def test_hosted_suites_run_once_in_their_batches(self):
        for mode in [(), ('--ci',)]:
            status, runs = self.drive(*mode)
            self.assertEqual(status, 0)

            def batches(name):
                selected = []
                for index, line in enumerate(runs):
                    args = line.split()
                    if '--filter' in args and not re.search(args[args.index('--filter') + 1], name):
                        continue
                    if '--skip' in args and re.search(args[args.index('--skip') + 1], name):
                        continue
                    selected.append(index)
                return selected

            self.assertEqual(batches('WorkspaceUITests.MirrorModelTests/aCatchUpAfterAMacRelinkResumesTheText()'), [1])
            self.assertEqual(batches('WorkspaceUITests.MirrorModelTests/aDeltaDoesNotReassignTheOpenThreadsDetail()'), [1])
            self.assertEqual(batches('WorkspaceUITests.SidebarActionsTests/newThreadDimsUnderAPressAsATileDoes(_:)'), [1])
            for case in ('aTurnsEndMovesTheReplyOnce', 'anApprovalOpensAGapUnderItsStep',
                         'aChangeOnTheWayTurnsRoundWithoutAJump'):
                self.assertEqual(batches(f'WorkspaceUITests.ThreadCardViewTests/{case}()'), [2])
            for case in ('CalloutEdgeWindowTests/aLitCardChangesColourInPlace', 'LayerMotionTests/aStoppedRingKeepsItsPlace',
                         'NewThreadHorizonTests/itTravelsToTheFieldAndBack',
                         'ProjectCapsulesViewTests/theRingsStopWhenTheWindowIsNotInFront'):
                self.assertEqual(batches(f'WorkspaceUITests.{case}()'), [3])
            for run in runs[2:4]:
                self.assertTrue(run.startswith('1 0 test --skip-build --filter '))
            self.assertEqual(batches('WorkspaceUITests.PhoneListViewsTests/aCoveredListDoesNotFollowTheSelection(_:)'), [4])
            self.assertEqual(batches('WorkspaceUITests.PhoneListViewsTests/aCoveredListsTimesWaitForItsReturn(_:)'), [4])
            self.assertEqual(batches('WorkspaceUITests.TranscriptScrollTests/openingAStepLeavesItsRowWhereItWas()'), [4])
            self.assertEqual(
                batches('WorkspaceUITests.TranscriptScrollTests/reachingTheTopAsksForOneOlderPageAndKeepsTheReadersPlace()'),
                [4])
            self.assertEqual(batches('WorkspaceSyncTests.PhonePreviewStatusTests/revokedGrantClearsCodeAndSummary(_:)'), [4])
            self.assertEqual(batches('WorkspaceMirrorTests.MirrorRelayTests/oversizedTurnIsRefusedBeforeSending()'), [4])
            for adapter in ('Claude', 'Codex'):
                suite = f'{adapter}AdapterTests.{adapter}InspectorTests'
                self.assertEqual(batches(f'{suite}/aVersionThatDoesNotAnswerIsNotIncompatible()'), [4])
                self.assertEqual(batches(f'{suite}/other()'), [5])
            self.assertEqual(batches('WorkspaceUITests.MarkdownViewTests/aTokenDoesNotRerunTheGrouping()'), [5])
            self.assertEqual(batches('WorkspaceUITests.TranscriptWorkTests/aTokenReachesOneBlock(_:)'), [2])
            self.assertEqual(batches('WorkspaceUITests.SignInTests/logOutNeverWaitsLongForTheSideConnection()'), [5])
            self.assertEqual(batches('WorkspaceUITests.WorkspaceModelTests/other()'), [5])
            self.assertEqual(batches('WorkspaceMirrorTests.StoreTests/other()'), [5])

    def test_ci_preserves_failure_and_runs_remaining_batches(self):
        status, calls = self.drive('--ci', FAIL_ON='--skip ^(Codex')
        self.assertNotEqual(status, 0)
        self.assertEqual(len(calls), 7)

    def test_ci_keeps_a_motion_failure_and_runs_the_rest(self):
        status, calls = self.drive('--ci', FAIL_ON=r'--filter ^WorkspaceUITests\.(ThreadCardViewTests|TranscriptWorkTests)/')
        self.assertNotEqual(status, 0)
        self.assertEqual(len(calls), 7)

    def test_local_failure_never_tests_stale_outputs(self):
        status, calls = self.drive(FAIL_ON='-j')
        self.assertNotEqual(status, 0)
        self.assertEqual(len(calls), 1)

    def test_rejects_invalid_limits_and_empty_filter(self):
        for value in ['0', '-1', 'lots']:
            self.assertEqual(self.drive(B4APP_TEST_JOBS=value), (2, []))
        self.assertEqual(self.drive('--filter', ''), (2, []))
