"""Own a Pacemark virtual display until a fresh process verifies disconnect."""
from contextlib import contextmanager
import fcntl
import os
from pathlib import Path
import selectors
import subprocess
import sys
import time


DISPLAY_UNAVAILABLE = 77
QA_TIMED_OUT = 124
WINDOW_CAPTURE_TIMEOUT = 20
READINESS_TIMEOUT = 15


class DisplayUnavailable(RuntimeError):
    pass


class QATimeout(RuntimeError):
    pass


@contextmanager
def display_lock(path=None, *, timeout=300):
    if path is None:
        path = Path.home() / 'Library/Caches/org.pacemark.qa-display.lock'
    path.parent.mkdir(parents=True, exist_ok=True)
    deadline = time.monotonic() + timeout
    waiting = False
    with path.open('ab') as lock:
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise QATimeout(f'Timed out waiting {timeout:g} seconds for the Pacemark QA display')
                if not waiting:
                    print('Waiting for the other Pacemark QA display session.', file=sys.stderr, flush=True)
                    waiting = True
                time.sleep(min(.1, remaining))
        # Keep the file in place so waiting and future processes always lock the same inode.
        yield lock


def stop(child):
    if child is None:
        return None
    if child.poll() is None:
        child.terminate()
        try:
            return child.wait(timeout=3)
        except subprocess.TimeoutExpired:
            child.kill()
    return child.wait()


def ready_line(child):
    deadline = time.monotonic() + READINESS_TIMEOUT
    line = bytearray()
    with selectors.DefaultSelector() as selector:
        selector.register(child.stdout, selectors.EVENT_READ)
        while (remaining := deadline - time.monotonic()) > 0 and selector.select(timeout=remaining):
            chunk = os.read(child.stdout.fileno(), 4096)
            if not chunk:
                return ''
            prefix, newline, _ = chunk.partition(b'\n')
            line.extend(prefix)
            if newline:
                return line.decode().strip()
    raise QATimeout(f'QA child did not send a complete readiness line within {READINESS_TIMEOUT}s')


@contextmanager
def virtual_display(helper, *, place=True, scale=None):
    if scale is not None and scale not in (1, 2):
        raise ValueError('Expected a 1x or 2x QA display')
    with display_lock() as lock:
        # The owner inherits the lock, while this controller alone holds the pipe's writer.
        # On controller death the owner gets EOF and releases the lock as it exits.
        command = [helper, 'display' if place else 'display-smoke']
        if scale is not None:
            command.extend(['--scale', str(scale)])
        with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
                              pass_fds=(lock.fileno(),)) as child:
            display_id = None
            try:
                line = ready_line(child)
                if not line:
                    if child.wait(timeout=1) == DISPLAY_UNAVAILABLE:
                        raise DisplayUnavailable('This macOS session cannot create a Pacemark virtual display')
                    raise RuntimeError('QA display exited before it was ready')
                display_id = str(int(line))
                yield child, display_id
            finally:
                status = stop(child)
                if display_id is not None:
                    result = subprocess.run([helper, 'display-disconnected', display_id], timeout=4)
                    if status != 0 or result.returncode != 0:
                        raise RuntimeError('QA display teardown failed')


if __name__ == '__main__':
    try:
        with virtual_display(Path(sys.argv[1]), place=False) as (_, display_id):
            print(f'QA display {display_id} connected', flush=True)
        print(f'QA display {display_id} disconnected', flush=True)
    except DisplayUnavailable as error:
        print(error, file=sys.stderr)
        sys.exit(DISPLAY_UNAVAILABLE)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
