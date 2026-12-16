#!/usr/bin/env python3
"""Exercise display ownership across processes without WindowServer."""
import fcntl
import os
from pathlib import Path
import selectors
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

from display_session import DisplayRun, display_lock


HANG_GUARD = 120
SCRIPT = Path(__file__).resolve().with_name('display_session.py')
HOLD_DISPLAY = '''
from pathlib import Path
import signal
import sys
from display_session import virtual_display

def terminate(*_):
    raise SystemExit(0)

signal.signal(signal.SIGTERM, terminate)
with virtual_display(Path(sys.argv[1]), place=False) as (owner, display_id):
    print(display_id, owner.pid, flush=True)
    signal.pause()
'''
# A fake HOME can break version-manager shims on PATH. Reuse this test's Python.
HELPER = '#!' + sys.executable + '''
import os
from pathlib import Path
import signal
import sys
import time

root = Path(os.environ['FAKE_ROOT'])
name = os.environ['FAKE_RUN']

def mark(event):
    (root / (name + '-' + event)).touch()

if sys.argv[1] in ('display', 'display-smoke'):
    if name == 'no-placement' and sys.argv[1] == 'display':
        sys.exit('This host cannot position a virtual display')
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    mark('started')
    print(43 if '--beside-owned-display' in sys.argv else 42, flush=True)
    if name == 'crash':
        sys.stdin.buffer.read()
        mark('owner-gone')
    elif name in ('mode-switch', 'fallback', 'limited'):
        while (scale := sys.stdin.read(1)):
            mark('requested-' + scale)
            supported = name == 'mode-switch' or (name == 'limited' and scale == '2')
            print('ready ' + scale if supported else 'unavailable no matching mode', flush=True)
    else:
        signal.pause()
elif sys.argv[1] == 'display-mode':
    assert name == 'fallback' and sys.argv[2:] == ['42', '--scale', '2']
else:
    assert sys.argv[1] == 'display-disconnected' and sys.argv[2] in ('42', '43')
    mark('verifying')
    if name == 'first':
        while not (root / 'finish-verification').exists():
            time.sleep(.02)
    mark('verified')
    mark('verified-' + sys.argv[2])
'''


def start_controller(helper, *, env, cwd=None):
    return subprocess.Popen(
        [sys.executable, '-c', HOLD_DISPLAY, helper], cwd=cwd, env=env,
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        text=True, start_new_session=True,
    )


def read_display_owner(controller):
    with selectors.DefaultSelector() as selector:
        selector.register(controller.stdout, selectors.EVENT_READ)
        if selector.select(timeout=HANG_GUARD):
            line = controller.stdout.readline().split()
            if line:
                display_id, owner_pid = map(int, line)
                return str(display_id), owner_pid
            _, error = controller.communicate(timeout=HANG_GUARD)
            raise RuntimeError(f'Test controller exited before opening a display\n{error.strip()}')
    raise RuntimeError('Test controller timed out before opening a display')


def clean_controller(controller, owner_pid):
    if controller.poll() is None:
        controller.terminate()
    if owner_pid is not None:
        # Clean up the known helper if the intended crash recovery failed.
        try:
            os.kill(owner_pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    controller.communicate(timeout=HANG_GUARD)


def verify_live_controller_loss(helper):
    controller = start_controller(helper, env=dict(os.environ, PYTHONPATH=str(SCRIPT.parent)))
    owner_pid = None
    try:
        display_id, owner_pid = read_display_owner(controller)
        controller.kill()
        assert controller.wait(timeout=HANG_GUARD) == -signal.SIGKILL
        subprocess.run([helper, 'display-disconnected', display_id], check=True, timeout=HANG_GUARD)
        print(f'QA display {display_id} disconnected after controller loss', flush=True)
        with display_lock(timeout=HANG_GUARD):
            pass
        owner_pid = None
    finally:
        clean_controller(controller, owner_pid)


class DisplaySessionTests(unittest.TestCase):
    def setUp(self):
        state = tempfile.TemporaryDirectory()
        self.addCleanup(state.cleanup)
        self.root = Path(state.name)
        self.helper = self.root / 'helper'
        self.helper.write_text(HELPER)
        self.helper.chmod(0o700)

    def wait_for(self, event):
        deadline = time.monotonic() + HANG_GUARD
        while not (self.root / event).exists():
            if time.monotonic() >= deadline:
                self.fail(f'Timed out waiting for {event}')
            time.sleep(.02)

    def cycle(self, name):
        checkout = self.root / name
        checkout.mkdir()
        process = subprocess.Popen(
            [sys.executable, SCRIPT, self.helper], cwd=checkout,
            env=dict(os.environ, HOME=str(self.root), FAKE_ROOT=str(self.root), FAKE_RUN=name),
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            start_new_session=True,
        )
        self.addCleanup(process.communicate, timeout=HANG_GUARD)
        self.addCleanup(self.stop, process)
        return process

    def scope(self, body):
        scripts = self.root / 'Scripts' / 'qa'
        scripts.mkdir(parents=True)
        driver = scripts / 'pacemark-qa'
        shutil.copyfile(SCRIPT, scripts / SCRIPT.name)
        shutil.copyfile(SCRIPT.with_name('pacemark-qa'), driver)
        helper = self.root / 'Tools/PacemarkQA/.build/debug/PacemarkQA'
        helper.parent.mkdir(parents=True)
        shutil.copy2(self.helper, helper)
        swift = self.root / 'swift'
        swift.write_text('#!/bin/sh\nexit 0\n')
        swift.chmod(0o700)
        process = subprocess.Popen(
            [sys.executable, driver, 'run', '--', sys.executable, '-c', body, driver],
            env=dict(os.environ, HOME=str(self.root), PATH=f'{self.root}:{os.environ["PATH"]}',
                     FAKE_ROOT=str(self.root), FAKE_RUN='mode-switch'),
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True,
        )
        self.addCleanup(process.communicate, timeout=HANG_GUARD)
        self.addCleanup(self.stop, process)
        return process

    @staticmethod
    def stop(process):
        if process.poll() is None:
            os.killpg(process.pid, signal.SIGKILL)

    def test_second_checkout_waits_through_disconnect_verification(self):
        first = self.cycle('first')
        self.addCleanup((self.root / 'finish-verification').touch)
        self.wait_for('first-verifying')
        second = self.cycle('second')

        # Wait for explicit contention while the first controller verifies disconnect.
        with selectors.DefaultSelector() as selector:
            selector.register(second.stderr, selectors.EVENT_READ)
            self.assertTrue(selector.select(timeout=HANG_GUARD))
            self.assertIn('Waiting for the other Pacemark QA display session', second.stderr.readline())
        self.assertFalse((self.root / 'second-started').exists())
        (self.root / 'finish-verification').touch()
        for process in (first, second):
            output, error = process.communicate(timeout=HANG_GUARD)
            self.assertEqual(process.returncode, 0, output + error)
        self.assertTrue((self.root / 'second-verified').exists())

    def test_wait_ends_at_a_deadline(self):
        lock_path = self.root / 'test.lock'
        with lock_path.open('ab') as owner:
            fcntl.flock(owner, fcntl.LOCK_EX)
            with self.assertRaisesRegex(RuntimeError, 'Timed out waiting'):
                with display_lock(lock_path, timeout=.04):
                    self.fail('Acquired a held display lock')
        with display_lock(lock_path, timeout=.04):
            pass

    def test_profile_smoke_does_not_need_display_placement(self):
        process = self.cycle('no-placement')
        output, error = process.communicate(timeout=HANG_GUARD)
        self.assertEqual(process.returncode, 0, output + error)
        self.assertTrue((self.root / 'no-placement-verified').exists())

    def test_repeated_scale_and_in_place_switch_keep_one_owner(self):
        with patch.dict(os.environ, HOME=str(self.root), FAKE_ROOT=str(self.root), FAKE_RUN='mode-switch'):
            run = DisplayRun(self.helper)
            try:
                self.assertEqual(run.connect(1), '42')
                first = run.child
                self.assertEqual(run.connect(1), '42')
                self.assertFalse((self.root / 'mode-switch-requested-1').exists())
                self.assertEqual(run.connect(2), '42')
                self.assertIs(run.child, first)
                self.assertEqual(run.scale, 2)
                self.assertEqual(run.creations, {1: 1, 2: 0})
                self.assertFalse((self.root / 'mode-switch-verified').exists())
            finally:
                run.close()
        self.assertTrue((self.root / 'mode-switch-verified').exists())

    def test_fallback_keeps_both_owned_displays_until_exit(self):
        with patch.dict(os.environ, HOME=str(self.root), FAKE_ROOT=str(self.root), FAKE_RUN='fallback'):
            run = DisplayRun(self.helper)
            try:
                self.assertEqual(run.connect(2), '42')
                first = run.child
                self.assertEqual(run.connect(1), '43')
                self.assertIsNot(run.child, first)
                self.assertIsNone(first.poll())
                self.assertEqual(run.creations, {1: 1, 2: 1})
                self.assertEqual(run.connect(2), '42')
                self.assertIs(run.child, first)
                self.assertFalse((self.root / 'fallback-verified').exists())
            finally:
                run.close()
        for display_id in ('42', '43'):
            self.assertTrue((self.root / f'fallback-verified-{display_id}').exists())

    def test_fallback_rejects_a_second_creation_at_the_same_scale(self):
        with patch.dict(os.environ, HOME=str(self.root), FAKE_ROOT=str(self.root), FAKE_RUN='limited'):
            run = DisplayRun(self.helper)
            try:
                run.connect(1)
                run.connect(2)
                with self.assertRaisesRegex(RuntimeError, 'creation limit exceeded'):
                    run.connect(1)
                self.assertEqual(run.creations, {1: 1, 2: 0})
            finally:
                run.close()

    def test_scoped_command_failure_verifies_disconnect(self):
        process = self.scope('''
import subprocess
import sys
subprocess.run([sys.executable, sys.argv[1], 'display', 'probe'], check=True)
sys.exit(19)
''')
        output, error = process.communicate(timeout=HANG_GUARD)
        self.assertEqual(process.returncode, 19, output + error)
        self.assertIn('QA display creations: 1x=0, 2x=1', error)
        self.assertTrue((self.root / 'mode-switch-verified').exists())

    def test_terminating_scoped_controller_verifies_disconnect(self):
        process = self.scope('''
import signal
import subprocess
import sys
subprocess.run([sys.executable, sys.argv[1], 'display', 'probe'], check=True)
signal.pause()
''')
        with selectors.DefaultSelector() as selector:
            selector.register(process.stdout, selectors.EVENT_READ)
            self.assertTrue(selector.select(timeout=HANG_GUARD))
            self.assertEqual(process.stdout.readline().strip(), '42')
        process.terminate()
        output, error = process.communicate(timeout=HANG_GUARD)
        self.assertEqual(process.returncode, 143, output + error)
        self.assertTrue((self.root / 'mode-switch-verified').exists())

    def test_killing_controller_releases_display_and_lock(self):
        controller = start_controller(
            self.helper, cwd=self.root,
            env=dict(os.environ, HOME=str(self.root), FAKE_ROOT=str(self.root),
                     FAKE_RUN='crash', PYTHONPATH=str(SCRIPT.parent)),
        )
        owner_pid = None
        self.addCleanup(lambda: clean_controller(controller, owner_pid))
        display_id, owner_pid = read_display_owner(controller)
        self.assertEqual(display_id, '42')
        controller.kill()
        self.assertEqual(controller.wait(timeout=HANG_GUARD), -signal.SIGKILL)
        second = self.cycle('after-crash')
        output, error = second.communicate(timeout=HANG_GUARD)
        self.assertEqual(second.returncode, 0, output + error)
        self.assertTrue((self.root / 'crash-owner-gone').exists())
        owner_pid = None
        self.assertTrue((self.root / 'after-crash-verified').exists())


if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == '--live':
        verify_live_controller_loss(Path(sys.argv[2]).resolve())
    else:
        unittest.main()
