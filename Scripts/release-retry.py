"""Retry read-only release commands without forwarding partial stdout."""
import shlex
import subprocess
import sys
import time


def retry_read(*argv, timeout=None):
    for attempt in range(1, 6):
        try:
            return subprocess.check_output(argv, timeout=timeout)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
            if attempt == 5:
                raise
            reason = (f"exit {error.returncode}" if isinstance(error, subprocess.CalledProcessError)
                      else f"timed out after {timeout}s")
            command = shlex.join(argv).replace("\n", "\\n")
            print(f"release: retrying {command} ({reason}, attempt {attempt + 1}/5 in 2s)",
                  file=sys.stderr, flush=True)
            time.sleep(2)


if __name__ == "__main__":
    try:
        sys.stdout.buffer.write(retry_read(*sys.argv[1:]))
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode if error.returncode >= 0 else 128 - error.returncode)
    except OSError as error:
        sys.exit(f"release: {error}")
