#!/usr/bin/env python3
"""Runs integration_test/ios_smoke_test.dart on a simulator and does not wait for ever when the start hangs.

    python3 tool/ci_ios_smoke.py <simulator id> <folder for what a hang leaves behind>

`flutter test` finds the app by one line in the simulator's log, and waits for it without a limit. On a slow runner that line is missed now
and then: the app stands at its launch screen (the test begins only when the tool is connected) until the job is stopped an hour later.
So: [LIMIT] seconds after the build is done with no result, the state is kept (the log of the app, what its threads do, a picture), the
run is stopped and tried again, once. A test that ran and failed is a failure at once: it is not tried again.
"""
import os
import re
import signal
import subprocess
import sys
import time

LIMIT = 600  # (a good run takes 1 to 3 minutes after the build)
BUNDLE = 'io.github.nfa04.notation'
device, out = sys.argv[1], sys.argv[2]


def run(*cmd, limit=60, into=None):
    try:
        done = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=limit).stdout
    except (subprocess.TimeoutExpired, OSError) as e:
        done = str(e).encode()
    if into:
        with open(os.path.join(out, into), 'wb') as f:
            f.write(done)
    return done.decode(errors='replace')


def attempt(n):
    """The exit code of the run, or None when its start hung."""
    log = os.path.join(os.environ.get('RUNNER_TEMP', '/tmp'), 'ios-smoke-%s-%d.log' % (device, n))
    with open(log, 'wb') as f:
        p = subprocess.Popen(['flutter', 'test', 'integration_test/ios_smoke_test.dart', '-d', device], stdout=f, stderr=subprocess.STDOUT, start_new_session=True)
    shown, built = 0, None
    while True:
        code = p.poll()
        with open(log, 'rb') as f:
            f.seek(shown)
            new = f.read()
        shown += len(new)
        sys.stdout.buffer.write(new)
        sys.stdout.flush()
        if built is None and b'Xcode build done' in open(log, 'rb').read():
            built = time.time()
        if code is not None:
            text = open(log, errors='replace').read()
            lost = code != 0 and re.search(r'Connecting to the VM Service timed out|Error waiting for a debug connection', text)
            return None if lost else code
        if built and time.time() - built > LIMIT:
            print('::warning::no result %d s after the build: the start hangs (attempt %d)' % (LIMIT, n), flush=True)
            os.makedirs(out, exist_ok=True)
            pids = run('pgrep', '-f', 'Runner.app/Runner').split()
            if pids and pids[-1].isdigit():
                run('sample', pids[-1], '5', into='sample-%d.txt' % n)
            run('xcrun', 'simctl', 'spawn', device, 'log', 'show', '--last', '15m', '--style', 'compact', '--predicate', 'process == "Runner"', limit=120, into='app-%d.log' % n)
            run('xcrun', 'simctl', 'io', device, 'screenshot', os.path.join(out, 'screen-%d.png' % n))
            os.killpg(p.pid, signal.SIGKILL)
            p.wait()
            return None
        time.sleep(2)


for n in (1, 2):
    code = attempt(n)
    if code is not None:
        sys.exit(code)
    print('The tool did not reach the app (attempt %d of 2).' % n, flush=True)
    # (the app of this attempt goes, with its data: the test wants an empty library)
    run('xcrun', 'simctl', 'terminate', device, BUNDLE)
    run('xcrun', 'simctl', 'uninstall', device, BUNDLE)
sys.exit(1)
