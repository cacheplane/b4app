#!/usr/bin/env python3
"""Read a Simulator runtime's SF Symbols catalogs once, so the layout tests never wait on them (D-324).

A context menu's items are made about 0.15 s into a long press, on the app's main thread, and their
symbols are looked up in CoreUI's catalog there. On a hosted runner's fresh disk the catalog's pages
were read then, for 1 to 8 s, and a press whose finger lifted first was a tap. Read whole, once, the
catalogs are in the host's page cache before any test.
"""
import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

CHUNK = 8 << 20


def runtime_root(udid, devices, runtimes):
    """The runtime root of the device `udid`, from `simctl list devices` and `simctl list runtimes`."""
    identifier = next((runtime for runtime, group in devices['devices'].items()
                       for device in group if device['udid'] == udid), None)
    if identifier is None:
        raise ValueError(f'No Simulator {udid}.')
    root = next((r.get('runtimeRoot') for r in runtimes['runtimes'] if r['identifier'] == identifier), None)
    if not root:
        raise ValueError(f'No runtime root for {identifier}.')
    return Path(root)


def catalogs(root):
    return sorted((root / 'System/Library/PrivateFrameworks/SFSymbols.framework').glob('*.bundle/Assets.car'))


def read(paths):
    """Reads each file whole; returns (bytes, seconds) for each."""
    results = []
    for path in paths:
        started = time.monotonic()
        size = 0
        with path.open('rb') as file:
            while chunk := file.read(CHUNK):
                size += len(chunk)
        results.append((path, size, time.monotonic() - started))
    return results


def simctl_json(*args):
    output = subprocess.run(['xcrun', 'simctl', 'list', *args, '--json'],
                            check=True, capture_output=True, text=True, timeout=300).stdout
    return json.loads(output)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('udid')
    args = parser.parse_args(argv)
    root = runtime_root(args.udid, simctl_json('devices'), simctl_json('runtimes'))
    paths = catalogs(root)
    if not paths:
        raise SystemExit(f'No SF Symbols catalogs under {root}.')
    for path, size, seconds in read(paths):
        print(f'{path.parent.name}: {size / (1 << 20):.0f} MB in {seconds:.1f} s')
    return 0


if __name__ == '__main__':
    sys.exit(main())
