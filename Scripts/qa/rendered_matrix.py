"""Run the checked-in rendered fixtures on the isolated QA screen."""
import argparse
from contextlib import contextmanager
import csv
import fnmatch
import json
import os
from pathlib import Path
import signal
import subprocess
import time

from display_session import DISPLAY_UNAVAILABLE, QA_TIMED_OUT, WINDOW_CAPTURE_TIMEOUT, QATimeout
from rendered_fixtures import PANES, STATUS_TUNING, manifest
from rendered_layout import HELPER, ROOT, measure, run_tool, selected

DRIVER = ROOT / 'Scripts/qa/pacemark-qa'
APPEARANCE = {'light': 'NSAppearanceNameAqua', 'dark': 'NSAppearanceNameDarkAqua'}
POSE_TIMEOUT = 45
SETTINGS_AX_READY_TIMEOUT = 10
# Keep the normal CI pass small while checking both bounding widths, theme and scale.
SMOKE_POSES = {
    'ledger-name-only', 'ledger-chrome', 'ledger-banked-columns', 'ledger-account-rhythm',
    'ledger-width-384--1', 'ledger-width-750-+1', 'banked-resets-confirmation',
    'settings-menuBar-long-name', 'settings-menuBar-800-normal-top', 'settings-menuBar-labels-wide',
    'settings-appearance-720-normal-top', 'settings-accounts-long', 'settings-notification-checklist',
    'settings-reminder-editor', 'settings-source-sheet', 'settings-warm-up-tables',
    'status-single', 'status-overflow-compact', 'status-six-meters-limited', 'callout-weekly', 'callout-fallback',
}


def select_profile(cases, profile):
    if profile == 'full':
        return cases
    missing = SMOKE_POSES - {case['id'] for case in cases}
    if missing:
        raise ValueError(f'Smoke poses missing from the full manifest: {", ".join(sorted(missing))}')
    return [case for case in cases if case['id'] in SMOKE_POSES]


def write(path, body):
    path.write_text(json.dumps(body, ensure_ascii=False, indent=2) + '\n')


def command(args, *, timeout=45):
    return subprocess.run(args, capture_output=True, text=True, timeout=timeout, cwd=ROOT)


def checked(result, allowed=(0,)):
    if result.returncode == QA_TIMED_OUT:
        raise QATimeout(result.stderr.strip())
    if result.returncode not in allowed:
        raise RuntimeError(result.stderr.strip() or result.stdout.strip() or f'Command exited {result.returncode}')
    return result.stdout


@contextmanager
def capture_deadline(seconds):
    """Bound the entire pose, including in-process pixel measurements."""
    def expire(_signal, _frame):
        raise QATimeout(f'Capture and measurement exceeded {seconds:g}s')

    previous = signal.signal(signal.SIGALRM, expire)
    try:
        signal.setitimer(signal.ITIMER_REAL, seconds)
        yield
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0)
        signal.signal(signal.SIGALRM, previous)


def read_geometry(qa, window, *, ready_targets=()):
    deadline = time.monotonic() + SETTINGS_AX_READY_TIMEOUT
    while True:
        ax = json.loads(checked(qa('geometry', '--window', window)))
        if all(any(selected(node, target) for node in ax['geometry']) for target in ready_targets):
            return ax
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            # Keep the snapshot so the normal checks still report missing targets.
            return ax
        time.sleep(min(0.25, remaining))


def capture_case(case, look, folder, qa):
    launch = case['launch']
    checked(qa('launch', *launch, '--appearance', look, timeout=30))
    if '--key' in launch and '--pane' in launch:
        # The native key sidebar can restore another selection as its focus settles.
        pane = launch[launch.index('--pane') + 1]
        heading = {'id': 'settings.paneTitle', 'title': PANES[pane], 'role': 'AXHeading'}
        for _ in range(2):
            checked(qa('ax', 'select-pane', pane, '--window', 'settings'))
            ax = read_geometry(qa, 'settings', ready_targets=[heading])
            if any(selected(node, heading) for node in ax['geometry']):
                break
        else:
            raise RuntimeError(f'Settings sidebar did not settle on {PANES[pane]}')
    window = case['window']
    for action in case['actions']:
        if action[0] == 'wait':
            time.sleep(float(action[1]))
        else:
            primary = 'popover' if window == 'reset-confirmation' else 'settings' if window == 'settings-confirmation' else window
            selected_window = ('--window', primary) if action[0] == 'ax' and '--window' not in action else ()
            checked(qa(*action, *selected_window))
            if window != 'settings-confirmation':
                time.sleep(0.45)
    ax = None
    targets = case.get('targets', {})
    if case['actions'] and window == 'settings-confirmation' and targets:
        # A sheet opened by an action animates in; a fixed pause raced it on a busy machine
        # (settings-source-sheet: "dialog: target missing"). Wait for its targets to appear,
        # then capture; geometry is read again after the shot so it matches the image.
        read_geometry(qa, window, ready_targets=[spec['match'] for spec in targets.values()])
    if window == 'settings' and {'pane-scroll', 'pane-heading'} <= targets.keys():
        # A composited Settings panel can precede its SwiftUI AX children. Wait for
        # the intended pane before capturing and keep the same AX snapshot to measure.
        ready_targets = [targets[name]['match'] for name in ('pane-scroll', 'pane-heading')]
        ax = read_geometry(qa, window, ready_targets=ready_targets)
    image = folder / f'{case["id"]}-{look}.png'
    for attempt in range(3):
        shot = qa('shot', str(image), '--window', window, timeout=WINDOW_CAPTURE_TIMEOUT + 3)
        if shot.returncode == 0 or attempt == 2:
            checked(shot)
            break
        if shot.stderr.strip() not in {'QA window missing or outside display',
                                      "QA reset confirmation hasn't reached the compositor"}:
            checked(shot)
        time.sleep(.4)
    metadata = json.loads(image.with_suffix('.capture.json').read_text())
    if ax is None:
        ax = read_geometry(qa, window)
    write(image.with_suffix('.ax.json'), ax)
    result = measure(image, metadata, ax, {**case, 'appearance': APPEARANCE[look]})
    output = image.with_suffix('.layout.json')
    write(output, result)
    return {'status': 'failed' if result['violations'] else 'passed', 'report': output.name,
            'violations': result['violations']}


def run_scale(root, scale, cases, looks, *, deadline=None):
    folder = root / f'{scale}x'
    folder.mkdir()

    def qa(*args, timeout=45):
        try:
            return command([DRIVER, *args], timeout=timeout)
        except subprocess.TimeoutExpired as error:
            operation = ' '.join(args[:2]) if args[0] == 'display' else args[0]
            raise QATimeout(f'QA {operation} timed out after {timeout:g}s') from error

    def time_left(limit):
        remaining = limit if deadline is None else min(limit, deadline - time.monotonic())
        if remaining <= 0:
            raise QATimeout('Live matrix time budget exhausted')
        return remaining

    expected = {(case['id'], look) for case in cases for look in looks}
    report = {
        'scale': scale, 'status': 'failed', 'display': None, 'teardown': 'not started',
        'expectedPoses': len(expected), 'poses': {},
    }
    observed = set()
    scale_start = time.monotonic()
    try:
        print(f'{scale}x starting QA display', flush=True)
        result = qa('display', 'up', '--scale', str(scale), timeout=time_left(420))
        if result.returncode == DISPLAY_UNAVAILABLE:
            report.update(status='infrastructure unavailable', reason=result.stderr.strip())
            return report
        checked(result)
        report['display'] = json.loads(checked(qa('display', 'info', timeout=time_left(15))))
        if report['display']['scale'] != scale:
            raise RuntimeError('Connected display scale does not match the matrix')
        preflight = command([HELPER, 'preflight'], timeout=time_left(15))
        if preflight.returncode == DISPLAY_UNAVAILABLE:
            report.update(status='infrastructure unavailable', reason=preflight.stderr.strip())
            return report
        checked(preflight)
        for look in looks:
            for case in cases:
                key = f'{case["id"]}-{look}'
                pose_start = time.monotonic()
                print(f'{scale}x {key}: starting', flush=True)
                try:
                    with capture_deadline(time_left(POSE_TIMEOUT)):
                        result = capture_case(case, look, folder, qa)
                    if 'report' in result:
                        observed.add((case['id'], look))
                except (QATimeout, subprocess.TimeoutExpired) as error:
                    report['poses'][key] = {'status': 'timed out', 'violations': [str(error)],
                                            'elapsedSeconds': round(time.monotonic() - pose_start, 2)}
                    raise QATimeout(f'{key}: {error}') from error
                except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as error:
                    result = {'status': 'missing', 'violations': [str(error)]}
                    report['poses'][key] = result
                    preflight = command([HELPER, 'preflight'], timeout=time_left(15))
                    if preflight.returncode == DISPLAY_UNAVAILABLE:
                        report['reason'] = preflight.stderr.strip()
                        report['infrastructureUnavailable'] = True
                        if all(pose['status'] != 'failed' for pose in report['poses'].values()):
                            report['status'] = 'infrastructure unavailable'
                        return report
                result['elapsedSeconds'] = round(time.monotonic() - pose_start, 2)
                report['poses'][key] = result
                details = f' ({result["violations"][0]})' if result['violations'] else ''
                print(f'{scale}x {key}: {result["status"]} in {result["elapsedSeconds"]:g}s{details}', flush=True)
        report['missing'] = sorted(f'{case}-{look}' for case, look in expected - observed)
        if not report['missing'] and all(result['status'] == 'passed' for result in report['poses'].values()):
            report['status'] = 'passed'
    except (QATimeout, subprocess.TimeoutExpired) as error:
        report.update(timedOut=True, reason=str(error))
        print(f'{scale}x timed out: {error}', flush=True)
    except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as error:
        report['reason'] = str(error)
    finally:
        report.setdefault('missing', sorted(f'{case}-{look}' for case, look in expected - observed))
        report['elapsedSeconds'] = round(time.monotonic() - scale_start, 2)
        write(folder / 'result.json', report)
    return report


def finish_live(output, results):
    # Writing per-pose evidence happens as we capture. Record the shared teardown
    # after both scales finish, including when the matrix runs out of time.
    teardown = 'fixture stopped; display disconnect verified'
    creations = {}
    try:
        info = json.loads(checked(command([DRIVER, 'display', 'info'], timeout=15)))
        creations = info['creations']
        checked(command([DRIVER, 'display', 'down'], timeout=30))
    except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as error:
        teardown = f'failed: {error}'
        for report in results:
            report['status'] = 'failed'
    for report in results:
        if report['display'] is not None or teardown.startswith('failed:'):
            report['teardown'] = teardown
        folder = output / f'{report["scale"]}x'
        for pose in report['poses'].values():
            if 'report' in pose:
                path = folder / pose['report']
                measured = json.loads(path.read_text())
                measured['capture']['teardown'] = report['teardown']
                write(path, measured)
                write(path.with_suffix('').with_suffix('.capture.json'), measured['capture'])
        write(folder / 'result.json', report)
    return creations


def run_raster(root):
    bundle = Path(os.environ.get('PACEMARK_QA_SOURCE_APP', ROOT / 'Pacemark.app'))
    binary = Path(os.environ.get('PACEMARK_QA_RASTER_BINARY', bundle / 'Contents/MacOS/Pacemark'))
    if not binary.is_file():
        checked(command([ROOT / 'Scripts/build-app.sh', 'debug'], timeout=1200))
    # This is the offscreen render command. Demo selection and render dispatch both
    # precede app composition and can neither create a window nor poll a provider.
    result = command([binary, '--demo', '--render-menubar', root, '--qa-raster-matrix'],
                     timeout=600)
    checked(result)
    with (root / 'raster-matrix.csv').open() as file:
        rows = list(csv.DictReader(file))
    keys = set()
    for row in rows:
        key = tuple(row[field] for field in ('icon', 'text', 'weight', 'number', 'tick', 'stroke', 'mark', 'appearance', 'scale'))
        if key in keys or row['painted'] != 'true' or int(row['width']) <= 0 or int(row['height']) <= 0:
            raise ValueError(f'Invalid or duplicate raster configuration {key}')
        keys.add(key)
    from itertools import product
    expected = set()
    for icon, size, weight, number, tick, stroke, mark, look, scale in product(*STATUS_TUNING, APPEARANCE, (1, 2)):
        expected.add((str(icon), size, weight, str(bool(number)).lower(), str(bool(tick)).lower(),
                      str(float(stroke)), str(mark), look, str(scale)))
    if keys != expected:
        raise ValueError(f'Raster manifest differs from output: {len(expected - keys)} missing, {len(keys - expected)} unexpected')
    return {'status': 'passed', 'captures': len(rows)}


def measure_stress():
    strings = [
        ('Account', 'Account identity and configuration'), ('Billing period', 'Billing period for this workspace'),
        ('Other models', 'Άλλα μοντέλα γλωσσικής έρευνας'), ('Personal', 'مختبر الأبحاث · research.example.test'),
        ('Weekly', '週間使用量 · 研究開発チーム'), ('$49.98', '$1,234,567.89'), ('4h 59m', '12 days 14 hours'),
    ]
    shaped = iter(run_tool('text-metrics', data=json.dumps([
        {'text': text, 'size': size, 'weight': 'semibold', 'design': 'system'}
        for pair in strings for text, size in zip(pair, [11, 11])
    ])))
    evidence = []
    for full, longer in strings:
        base, stress = next(shaped), next(shaped)
        ratio = stress['advance'] / base['advance']
        if ratio < 1.3:
            raise ValueError(f'{longer!r} adds less than 30% of the measured advance')
        evidence.append({'full': full, 'stressed': longer, 'base': base, 'stress': stress, 'ratio': ratio})
    return evidence


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path, nargs='?')
    parser.add_argument('--scale', type=int, choices=(1, 2), action='append')
    parser.add_argument('--appearance', choices=APPEARANCE, action='append')
    parser.add_argument('--pose', action='append', help='Run named poses only (shell glob, repeatable)')
    parser.add_argument('--profile', choices=('full', 'smoke'), default='full')
    parser.add_argument('--live-budget', type=int, metavar='SECONDS', help='Time limit across both live scales')
    parser.add_argument('--list', action='store_true')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--raster-only', action='store_true')
    mode.add_argument('--live-only', action='store_true')
    args = parser.parse_args()
    if args.live_budget is not None and args.live_budget <= 0:
        parser.error('--live-budget must be positive')
    cases = select_profile(manifest(), args.profile)
    if args.list:
        print(json.dumps(cases, indent=2, ensure_ascii=False))
        return 0
    if not args.output:
        parser.error('output is required')
    if args.pose:
        patterns = args.pose
        if missing := [pattern for pattern in patterns if not any(fnmatch.fnmatch(c['id'], pattern) for c in cases)]:
            parser.error(f'No manifest poses match {missing}')
        cases = [case for case in cases if any(fnmatch.fnmatch(case['id'], pattern) for pattern in patterns)]
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    looks = list(dict.fromkeys(args.appearance or APPEARANCE))
    scales = list(dict.fromkeys(args.scale or (1, 2)))
    write(output / 'manifest.json', {'profile': args.profile, 'cases': cases, 'appearances': looks, 'scales': scales})
    deadline = time.monotonic() + args.live_budget if args.live_budget else None
    results = []
    extra = {}
    if not args.raster_only:
        try:
            for scale in scales:
                result = run_scale(output, scale, cases, looks, deadline=deadline)
                results.append(result)
                if result.get('timedOut'):
                    break
        finally:
            extra['displayCreations'] = finish_live(output, results)
        if any(result.get('timedOut') for result in results):
            write(output / 'result.json', {'scales': results, 'notRunScales': scales[len(results):], **extra})
            return 1
    try:
        if HELPER.is_file() and not args.raster_only:
            write(output / 'text-stress.json', measure_stress())
        if (not args.live_only and not args.pose
                and (not results or any(result['status'] != 'infrastructure unavailable' for result in results))):
            extra['raster'] = run_raster(output)
    except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as error:
        extra['rasterOrStress'] = {'status': 'failed', 'reason': str(error)}
        print(f'Offscreen raster or text stress failed: {error}', flush=True)
    write(output / 'result.json', {'scales': results, **extra})
    for result in results:
        print(f'{result["scale"]}x {result["status"]}: {result.get("reason", result["teardown"])}')
    if any(result['status'] == 'failed' for result in results) or 'rasterOrStress' in extra:
        return 1
    if any(result['status'] == 'infrastructure unavailable' for result in results):
        return DISPLAY_UNAVAILABLE
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
