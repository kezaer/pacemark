"""Retry read-only release commands without forwarding partial stdout."""
import argparse
import re
import shlex
import subprocess
import sys
import time


HTTP_STATUS = re.compile(
    rb"(?:\bhttp(?:/\d(?:\.\d)?)?(?:\s+status(?:\s+code)?)?[\s:]+|"
    rb"\b(?:returned error:|connect tunnel failed, response)\s+)([45]\d{2})\b", re.I,
)
AUTH_FAILURE = re.compile(
    rb"authentication failed|bad credentials|invalid credentials|could not read username|"
    rb"not logged into any github hosts|permission denied|certificate (?:verify failed|problem|has expired)", re.I,
)
TRANSPORT_FAILURE = re.compile(
    rb"\b(?:eof|econnreset|econnrefused|etimedout|ssl_error_syscall)\b|broken pipe|"
    rb"connection (?:reset|refused|closed|timed out|aborted)|unexpected disconnect|"
    rb"(?:i/o|tls handshake) timeout|operation timed out|context deadline exceeded|"
    rb"(?:could not resolve|no such) (?:host|proxy)|temporary failure in name resolution|"
    rb"network is unreachable|network connection was lost|http/2 stream .*not closed cleanly|"
    rb"nsurlerrordomain.*(?:-1001|-1003|-1004|-1005|-1006|-1009)\b", re.I,
)
# DNS, connection, partial transfer, timeout, TLS, and send/receive errors.
CURL_TRANSPORT_FAILURE = {5, 6, 7, 16, 18, 28, 35, 52, 55, 56, 92, 95, 96}
BACKOFF = 2


def is_transient(command, error):
    if isinstance(error, subprocess.TimeoutExpired):
        return True
    diagnostic = error.stderr or b""
    if AUTH_FAILURE.search(diagnostic):
        return False
    statuses = [int(status) for status in HTTP_STATUS.findall(diagnostic)]
    if statuses:
        return all(status == 429 or status >= 500 for status in statuses)
    if command == "curl":
        return error.returncode in CURL_TRANSPORT_FAILURE
    return bool(TRANSPORT_FAILURE.search(diagnostic))


def retry_read(*argv, timeout=None, deadline=None, quiet=False):
    expires = time.monotonic() + deadline if deadline is not None else None
    for attempt in range(1, 6):
        attempt_timeout = timeout
        if expires is not None:
            remaining = expires - time.monotonic()
            if remaining <= 0:
                raise subprocess.TimeoutExpired(argv, deadline)
            attempt_timeout = min(timeout, remaining) if timeout is not None else remaining
        try:
            return subprocess.check_output(argv, timeout=attempt_timeout, stderr=subprocess.PIPE)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
            if error.stderr and not quiet:
                print(error.stderr.decode(errors="replace").rstrip("\n"), file=sys.stderr, flush=True)
            if attempt == 5 or not is_transient(argv[0], error):
                raise
            if expires is not None and expires - time.monotonic() <= BACKOFF:
                raise
            reason = (f"exit {error.returncode}" if isinstance(error, subprocess.CalledProcessError)
                      else f"timed out after {attempt_timeout:g}s")
            command = shlex.join(argv).replace("\n", "\\n")
            print(f"release: retrying {command} ({reason}, attempt {attempt + 1}/5 in {BACKOFF}s)",
                  file=sys.stderr, flush=True)
            time.sleep(BACKOFF)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--deadline", type=float)
    parser.add_argument("--quiet", action="store_true")
    parser.add_argument("--allow-http-404", action="store_true")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    try:
        sys.stdout.buffer.write(retry_read(*args.command, deadline=args.deadline, quiet=args.quiet))
    except subprocess.CalledProcessError as error:
        # The feed read writes only the HTTP status to stdout, even on error.
        if args.allow_http_404 and error.returncode == 22 and error.output == b"404":
            sys.stdout.buffer.write(error.output)
            return 0
        return error.returncode if error.returncode >= 0 else 128 - error.returncode
    except subprocess.TimeoutExpired as error:
        print(f"release: {error}", file=sys.stderr)
        return 124
    except OSError as error:
        sys.exit(f"release: {error}")


if __name__ == "__main__":
    sys.exit(main())
