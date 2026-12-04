"""Run the checked-in rendered fixtures on the isolated QA screen."""
import argparse
import csv
import fnmatch
import json
import os
from pathlib import Path
import subprocess
import time

from display_session import DISPLAY_UNAVAILABLE
from rendered_fixtures import STATUS_TUNING, manifest
from rendered_layout import HELPER, ROOT, measure, run_tool

DRIVER = ROOT / 'Scripts/qa/pacemark-qa'
APPEARANCE = {'light': 'NSAppearanceNameAqua', 'dark': 'NSAppearanceNameDarkAqua'}


def write(path, body):
    path.write_text(json.dumps(body, ensure_ascii=False, indent=2) + '\n')


def command(args, *, env=None, timeout=45):
    return subprocess.run(args, env=env, capture_output=True, text=True, timeout=timeout, cwd=ROOT)


def checked(result, allowed=(0,)):
    if result.returncode not in allowed:
        raise RuntimeError(result.stderr.strip() or result.stdout.strip() or f'Command exited {result.returncode}')
    return result.stdout


def capture_case(case, look, folder, qa, *, reuse_fixture=False):
    if not reuse_fixture:
        launch = case['launch']
        checked(qa('launch', *launch, '--appearance', look, timeout=30))
        if '--key' in launch and '--pane' in launch:
            # The native key sidebar can restore another selection as its focus settles.
            pane = launch[launch.index('--pane') + 1]
            checked(qa('ax', 'select-pane', pane, '--window', 'settings'))
            time.sleep(0.45)
    window = case['window']
    for action in case['actions']:
        if action[0] == 'wait':
            time.sleep(float(action[1]))
        else:
            primary = 'popover' if window == 'reset-confirmation' else 'settings' if window == 'settings-confirmation' else window
            selected_window = ('--window', primary) if action[0] == 'ax' and '--window' not in action else ()
            checked(qa(*action, *selected_window))
            time.sleep(0.45)
    image = folder / f'{case["id"]}-{look}.png'
    for attempt in range(3):
        shot = qa('shot', str(image), '--window', window)
        if shot.returncode == 0 or attempt == 2:
            checked(shot)
            break
        if shot.stderr.strip() != 'QA window missing or outside display':
            checked(shot)
        time.sleep(.4)
    metadata = json.loads(image.with_suffix('.capture.json').read_text())
    ax = json.loads(checked(qa('geometry', '--window', window)))
    write(image.with_suffix('.ax.json'), ax)
    result = measure(image, metadata, ax, {**case, 'appearance': APPEARANCE[look]})
    output = image.with_suffix('.layout.json')
    write(output, result)
    return {'status': 'failed' if result['violations'] else 'passed', 'report': output.name,
            'violations': result['violations']}


def run_scale(root, scale, cases, looks):
    folder = root / f'{scale}x'
    folder.mkdir()
    env = dict(os.environ, PACEMARK_QA_SESSION=f'rendered:{folder}:{os.getpid()}',
               PACEMARK_QA_PASS_LOG=str(folder / 'session.log'))

    def qa(*args, timeout=45):
        return command([DRIVER, *args], env=env, timeout=timeout)

    expected = {(case['id'], look) for case in cases for look in looks}
    report = {
        'scale': scale, 'status': 'failed', 'display': None, 'teardown': 'not started',
        'expectedPoses': len(expected), 'poses': {},
    }
    observed = set()
    started = False
    try:
        result = qa('display', 'up', '--scale', str(scale), timeout=420)
        if result.returncode == DISPLAY_UNAVAILABLE:
            report.update(status='infrastructure unavailable', reason=result.stderr.strip())
            return report
        checked(result)
        started = True
        report['display'] = json.loads(checked(qa('display', 'info')))
        if report['display']['scale'] != scale:
            raise RuntimeError('Connected display scale does not match the matrix')
        preflight = command([HELPER, 'preflight'])
        if preflight.returncode == DISPLAY_UNAVAILABLE:
            report.update(status='infrastructure unavailable', reason=preflight.stderr.strip())
            return report
        checked(preflight)
        for look in looks:
            reusable_launch = None
            for case in cases:
                key = f'{case["id"]}-{look}'
                # Capture a pane's top and bottom on the same fixture. Controls
                # interacted with by a pose stay isolated from later launches.
                reuse = case['launch'] == reusable_launch
                reusable_launch = None
                try:
                    result = capture_case(case, look, folder, qa, reuse_fixture=reuse)
                    if 'report' in result:
                        observed.add((case['id'], look))
                    if not case['actions']:
                        reusable_launch = case['launch']
                except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as error:
                    result = {'status': 'missing', 'violations': [str(error)]}
                    report['poses'][key] = result
                    preflight = command([HELPER, 'preflight'])
                    if preflight.returncode == DISPLAY_UNAVAILABLE:
                        report['reason'] = preflight.stderr.strip()
                        report['infrastructureUnavailable'] = True
                        if all(pose['status'] != 'failed' for pose in report['poses'].values()):
                            report['status'] = 'infrastructure unavailable'
                        return report
                report['poses'][key] = result
                details = f' ({result["violations"][0]})' if result['violations'] else ''
                print(f'{scale}x {key}: {result["status"]}{details}', flush=True)
        report['missing'] = sorted(f'{case}-{look}' for case, look in expected - observed)
        if not report['missing'] and all(result['status'] == 'passed' for result in report['poses'].values()):
            report['status'] = 'passed'
    except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as error:
        report['reason'] = str(error)
    finally:
        if started:
            try:
                checked(qa('display', 'down'))
                report['teardown'] = 'fixture stopped; display disconnect verified'
            except (RuntimeError, OSError, subprocess.SubprocessError) as error:
                report.update(status='failed', teardown=f'failed: {error}')
        for result in report['poses'].values():
            if 'report' in result:
                path = folder / result['report']
                measured = json.loads(path.read_text())
                measured['capture']['teardown'] = report['teardown']
                write(path, measured)
                metadata_path = path.with_suffix('').with_suffix('.capture.json')
                write(metadata_path, measured['capture'])
        report.setdefault('missing', sorted(f'{case}-{look}' for case, look in expected - observed))
        write(folder / 'result.json', report)
    return report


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
    parser.add_argument('--list', action='store_true')
    parser.add_argument('--raster-only', action='store_true')
    args = parser.parse_args()
    cases = manifest()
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
    write(output / 'manifest.json', {'cases': cases, 'appearances': looks, 'scales': scales})
    results = [] if args.raster_only else [run_scale(output, scale, cases, looks) for scale in scales]
    extra = {}
    try:
        if HELPER.is_file() and not args.raster_only:
            write(output / 'text-stress.json', measure_stress())
        if not args.pose and (not results or any(result['status'] != 'infrastructure unavailable' for result in results)):
            extra['raster'] = run_raster(output)
    except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as error:
        extra['rasterOrStress'] = {'status': 'failed', 'reason': str(error)}
    write(output / 'result.json', {'scales': results, **extra})
    for result in results:
        print(f'{result["scale"]}x {result["status"]}: {result.get("reason", result["teardown"])}')
    if any(result['status'] == 'failed' for result in [*results, *extra.values()]):
        return 1
    if any(result['status'] == 'infrastructure unavailable' for result in results):
        return DISPLAY_UNAVAILABLE
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
