#!/usr/bin/env python3
"""Settle a booted Simulator before the layout tests: launch the harness once, then wait for the
device's own processes to go quiet.

`simctl bootstatus` returns while a first boot's background work is still running: on a 10-core Mac
the device's processes used two to five cores for 20 s after it, and again for a minute at four to
six minutes after the boot (poster and widget rendering, Screen Time, health, shortcuts). A hosted
runner has three cores, so that work starved the tests' first app launch (8 to 83 s against 1 to 4 s
for later launches) and stalled single XCTest calls past their 30 s limits. The gate record
2026-12-11-layout-stalls-settle has the numbers.

The device's CPU is the summed CPU time of its `launchd_sim` and every process under it, read from
`ps`. It is quiet once below `--quiet-percent` of one core for `--quiet-seconds` together; the wait
gives up after `--max-seconds` and the tests run anyway (the script never fails the job for a busy
device). One JSON line reports what it saw.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import time
import uuid


def seconds(text):
    """`ps` CPU time ([[dd-]hh:]mm:ss.ss) in seconds."""
    days, _, clock = text.rpartition('-')
    total = 0.0
    for part in clock.split(':'):
        total = total * 60 + float(part)
    return total + 86400 * int(days or 0)


def device_cpu(udid, ps_output):
    """CPU seconds used so far by the device's processes: its launchd_sim and all under it."""
    rows = {}
    for line in ps_output.splitlines():
        match = re.match(r'\s*(\d+)\s+(\d+)\s+(\S+)\s+(.*)', line)
        if match:
            rows[int(match[1])] = (int(match[2]), seconds(match[3]), match[4])
    roots = [pid for pid, row in rows.items() if 'launchd_sim' in row[2] and udid in row[2]]
    children = {}
    for pid, row in rows.items():
        children.setdefault(row[0], []).append(pid)
    seen, stack = set(), list(roots)
    while stack:
        pid = stack.pop()
        if pid not in seen:
            seen.add(pid)
            stack.extend(children.get(pid, []))
    return {pid: rows[pid][1] for pid in seen}, bool(roots)


def read_ps():
    return subprocess.run(['ps', '-Ao', 'pid=,ppid=,time=,command='], check=True,
                          capture_output=True, text=True, timeout=30).stdout


def warm(udid, app, bundle_id, launch_seconds):
    """Install and launch the harness once, so its first launch is not inside a test."""
    started = time.monotonic()
    subprocess.run(['xcrun', 'simctl', 'install', udid, app], check=True, timeout=300)
    env = dict(os.environ, SIMCTL_CHILD_LAYOUT_SCREEN='list')
    subprocess.run(['xcrun', 'simctl', 'launch', udid, bundle_id], check=True, env=env, timeout=300)
    time.sleep(launch_seconds)
    subprocess.run(['xcrun', 'simctl', 'terminate', udid, bundle_id], timeout=60)
    return round(time.monotonic() - started, 1)


def settle(udid, quiet_percent, quiet_seconds, max_seconds, interval, read=read_ps,
           clock=time.monotonic, sleep=time.sleep):
    started = clock()
    previous, found = device_cpu(udid, read())
    if not found:
        raise ValueError(f'No running Simulator {udid}.')
    samples, quiet_since = [], None
    while True:
        before = clock()
        sleep(interval)
        current, _ = device_cpu(udid, read())
        elapsed = clock() - before
        used = sum(cpu - previous.get(pid, 0.0) for pid, cpu in current.items())
        percent = round(100 * used / elapsed) if elapsed > 0 else 0
        now = clock() - started
        samples.append([round(now), percent])
        previous = current
        if percent < quiet_percent:
            quiet_since = now - elapsed if quiet_since is None else quiet_since
            if now - quiet_since >= quiet_seconds:
                return True, round(now, 1), samples
        else:
            quiet_since = None
        if now >= max_seconds:
            return False, round(now, 1), samples


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--udid', required=True)
    parser.add_argument('--app', help='The harness .app to install and launch once first')
    parser.add_argument('--bundle-id', default='com.cacheplane.b4app.layout-harness')
    parser.add_argument('--launch-seconds', type=float, default=5)
    parser.add_argument('--quiet-percent', type=float, default=50)
    parser.add_argument('--quiet-seconds', type=float, default=20)
    parser.add_argument('--max-seconds', type=float, default=240)
    parser.add_argument('--interval', type=float, default=5)
    args = parser.parse_args(argv)
    try:
        uuid.UUID(args.udid)
        report = {'udid': args.udid}
        if args.app:
            report['warm_launch_seconds'] = warm(args.udid, args.app, args.bundle_id, args.launch_seconds)
        quiet, waited, samples = settle(args.udid, args.quiet_percent, args.quiet_seconds,
                                        args.max_seconds, args.interval)
        report.update(quiet=quiet, waited_seconds=waited, samples=samples)
        print(json.dumps(report), flush=True)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired, ValueError, OSError) as error:
        print(f'Simulator settle failed: {error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
