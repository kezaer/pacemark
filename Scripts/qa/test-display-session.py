#!/usr/bin/env python3
"""Exercise display ownership across processes without WindowServer."""
import fcntl
import os
from pathlib import Path
import selectors
import signal
import subprocess
import sys
import tempfile
import time
import unittest

from display_session import display_lock


SCRIPT = Path(__file__).with_name('display_session.py')
HELPER = '''#!/usr/bin/env python3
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
    print(42, flush=True)
    signal.pause()
else:
    assert sys.argv[1:] == ['display-disconnected', '42']
    mark('verifying')
    if name == 'first':
        while not (root / 'finish-verification').exists():
            time.sleep(.02)
    mark('verified')
'''


class DisplaySessionTests(unittest.TestCase):
    def setUp(self):
        state = tempfile.TemporaryDirectory()
        self.addCleanup(state.cleanup)
        self.root = Path(state.name)
        self.helper = self.root / 'helper'
        self.helper.write_text(HELPER)
        self.helper.chmod(0o700)

    def wait_for(self, event):
        deadline = time.monotonic() + 8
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
        self.addCleanup(process.communicate, timeout=8)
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
            self.assertTrue(selector.select(timeout=8))
            self.assertIn('Waiting for the other Pacemark QA display session', second.stderr.readline())
        self.assertFalse((self.root / 'second-started').exists())
        (self.root / 'finish-verification').touch()
        for process in (first, second):
            output, error = process.communicate(timeout=8)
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
        output, error = process.communicate(timeout=8)
        self.assertEqual(process.returncode, 0, output + error)
        self.assertTrue((self.root / 'no-placement-verified').exists())


if __name__ == '__main__':
    unittest.main()
