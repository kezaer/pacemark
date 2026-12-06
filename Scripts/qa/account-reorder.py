#!/usr/bin/env python3
"""Capture a Codex account move inside a scoped Pacemark QA display session."""
import argparse
import json
from pathlib import Path
import time

from rendered_matrix import DRIVER, checked, command


def qa(*args):
    return checked(command([DRIVER, *args]))


def name_frames():
    geometry = json.loads(qa('geometry', '--window', 'popover'))['geometry']
    return {row['title']: row for row in geometry if row['id'] == 'ledger.account.name'}


def center(frame):
    return frame['x'] + frame['w'] / 2, frame['y'] + frame['h'] / 2


def mouse(phase, point):
    qa('mouse', phase, *map(str, point))
    time.sleep(.35)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    fixture = ('--scenario', 'ledger-groups', '--provider-reorder', '--labels', 'accounts', '--appearance', 'dark')
    qa('display', 'up', '--scale', '2')
    try:
        qa('launch', *fixture, '--popover', '--ledger-geometry', '--summary-slots', 'off', 'off')
        before = name_frames()
        top = center(before['100'])
        bottom = center(before['200'])
        if top[1] >= bottom[1]:
            raise RuntimeError('Expected Codex 100 above 200 before the drag')
        mouse('down', bottom)
        lifted = (bottom[0] + 32, top[1])
        mouse('drag', lifted)
        qa('shot', args.output / 'popover-account-preview-dark-2x.png', '--window', 'popover')
        if name_frames()['200']['x'] < before['200']['x'] + 24:
            raise RuntimeError('Expected the Codex 200 row to follow the drag')
        mouse('up', lifted)
        after = name_frames()
        if after['200']['y'] >= after['100']['y'] or abs(after['200']['x'] - before['200']['x']) > 2:
            raise RuntimeError('Expected Codex 200 above 100 and aligned after the drop')
        qa('shot', args.output / 'popover-account-reordered-dark-2x.png', '--window', 'popover')

        qa('launch', *fixture, '--status-item')
        geometry = json.loads(qa('geometry', '--window', 'status'))
        label = next(row['title'] for row in geometry['geometry'] if row['role'] == 'AXImage')
        if 'Codex 200' not in label or 'Codex 100' not in label or label.index('Codex 200') >= label.index('Codex 100'):
            raise RuntimeError(f'Expected the status item to read Codex 200 before 100: {label}')
        qa('shot', args.output / 'status-account-reordered-dark-2x.png', '--window', 'status')
        print(label)
    finally:
        qa('display', 'down')


if __name__ == '__main__':
    main()
