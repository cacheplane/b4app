"""Scripts/read_symbol_catalogs.py: the layout Simulator's SF Symbols catalogs are read whole (D-324)."""
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
ROOT = SCRIPTS.parent
sys.path.insert(0, str(SCRIPTS))
import read_symbol_catalogs  # noqa: E402

UDID = '173B261C-8BD2-4E03-88AD-F7E55DCD0B40'
RUNTIME = 'com.apple.CoreSimulator.SimRuntime.iOS-26-5'


class ReadSymbolCatalogsTests(unittest.TestCase):
    def test_the_device_runtime_root_and_its_catalogs_are_found_and_read_whole(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            framework = root / 'System/Library/PrivateFrameworks/SFSymbols.framework'
            for name, size in [('CoreGlyphs', 20 << 20), ('CoreGlyphsPrivate', 3)]:
                (framework / f'{name}.bundle').mkdir(parents=True)
                (framework / f'{name}.bundle/Assets.car').write_bytes(b'x' * size)
            (framework / 'Other.bundle').mkdir()
            devices = {'devices': {
                'com.apple.CoreSimulator.SimRuntime.iOS-18-0': [{'udid': 'OTHER'}],
                RUNTIME: [{'udid': UDID}]}}
            runtimes = {'runtimes': [
                {'identifier': 'com.apple.CoreSimulator.SimRuntime.iOS-18-0', 'runtimeRoot': '/nowhere'},
                {'identifier': RUNTIME, 'runtimeRoot': str(root)}]}
            found = read_symbol_catalogs.runtime_root(UDID, devices, runtimes)
            self.assertEqual(found, root)
            results = read_symbol_catalogs.read(read_symbol_catalogs.catalogs(found))
            self.assertEqual([(p.parent.name, size) for p, size, _ in results],
                             [('CoreGlyphs.bundle', 20 << 20), ('CoreGlyphsPrivate.bundle', 3)])

    def test_an_unknown_device_or_runtime_fails(self):
        with self.assertRaises(ValueError):
            read_symbol_catalogs.runtime_root(UDID, {'devices': {}}, {'runtimes': []})
        with self.assertRaises(ValueError):
            read_symbol_catalogs.runtime_root(
                UDID, {'devices': {RUNTIME: [{'udid': UDID}]}}, {'runtimes': []})

    def test_ci_reads_them_after_the_build_and_before_the_tests(self):
        workflow = (ROOT / '.github/workflows/ci.yml').read_text()
        build = workflow.index('./Scripts/test-ios-layout.sh --build-only -clonedSourcePackagesDirPath .spm')
        read = workflow.index('python3 Scripts/read_symbol_catalogs.py "$B4APP_LAYOUT_SIMULATOR_UDID"')
        tests = workflow.index('      - name: iOS navigation and banner regression tests\n')
        self.assertLess(build, read)
        self.assertLess(read, tests)
        self.assertTrue(textwrap.dedent(workflow).count('read_symbol_catalogs.py') == 1)


if __name__ == '__main__':
    unittest.main()
