#!/usr/bin/env python3
"""Capture Ledger drag previews and a saved account move in one QA display session."""
import argparse
import json
from pathlib import Path
import time

from rendered_matrix import DRIVER, checked, command


def qa(*args):
    return checked(command([DRIVER, *args]))


def name_frames():
    return {row['title']: row for row in popover_geometry() if row['id'] == 'ledger.account.name'}


def popover_geometry():
    return json.loads(qa('geometry', '--window', 'popover'))['geometry']


def card_nodes(provider):
    geometry = popover_geometry()
    card = next(i for i, row in enumerate(geometry) if row['id'] == f'popover.card.{provider}#0')
    members = {card}
    for i, row in enumerate(geometry):
        if row['parent'] in members:
            members.add(i)
    return [geometry[i] for i in sorted(members)]


def center(frame):
    return frame['x'] + frame['w'] / 2, frame['y'] + frame['h'] / 2


def mouse(phase, point):
    qa('mouse', phase, *map(str, point))
    time.sleep(.35)


def capture_preview(output, filename, start, end, verify):
    mouse('down', start)
    mouse('drag', end)
    try:
        verify()
        qa('shot', output / filename, '--window', 'popover')
    finally:
        qa('key', 'escape')
        mouse('up', end)


def header(nodes):
    return next(row for row in nodes if row['id'] == 'pds.card.title')


def verify_preview_regions(output):
    antigravity = card_nodes('antigravity')
    x, y = center(next(row for row in antigravity if row['id'] == 'ledger.account.detailLabel'))

    def card_follows_body_drag():
        if header(card_nodes('antigravity'))['x'] < header(antigravity)['x'] + 4:
            raise RuntimeError('Expected the single-account card header to follow its body drag')

    capture_preview(output, 'popover-single-card-body-drag-dark-2x.png', (x, y), (x + 8, y - 35), card_follows_body_drag)

    claude = card_nodes('claude')
    work = next(row for row in claude if row['id'] == 'ledger.account.name' and row['title'] == 'Work')
    weekly = next(row for row in claude if row['id'] == 'ledger.account.detailLabel' and
                  row['title'] == 'Weekly' and row['y'] > work['y'])
    x, y = center(weekly)

    def account_follows_limit_drag():
        shifted = card_nodes('claude')
        name = next(row for row in shifted if row['id'] == 'ledger.account.name' and row['title'] == 'Work')
        if name['x'] < work['x'] + 4 or abs(header(shifted)['x'] - header(claude)['x']) > 1:
            raise RuntimeError('Expected the account block to move with its limit while the card header stays put')

    capture_preview(output, 'popover-claude-account-subrow-drag-dark-2x.png', (x, y), (x + 8, y - 76), account_follows_limit_drag)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    fixture = ('--scenario', 'ledger-groups', '--provider-reorder', '--labels', 'accounts', '--appearance', 'dark')
    qa('display', 'up', '--scale', '2')
    try:
        qa('launch', *fixture, '--popover', '--ledger-geometry', '--summary-slots', 'off', 'off')
        verify_preview_regions(args.output)
        before = name_frames()
        top = center(before['100'])
        bottom = center(before['200'])
        if top[1] >= bottom[1]:
            raise RuntimeError('Expected ChatGPT 100 above 200 before the drag')
        mouse('down', bottom)
        lifted = (bottom[0] + 32, top[1])
        mouse('drag', lifted)
        qa('shot', args.output / 'popover-account-preview-dark-2x.png', '--window', 'popover')
        if name_frames()['200']['x'] < before['200']['x'] + 24:
            raise RuntimeError('Expected the ChatGPT 200 row to follow the drag')
        mouse('up', lifted)
        after = name_frames()
        if after['200']['y'] >= after['100']['y'] or abs(after['200']['x'] - before['200']['x']) > 2:
            raise RuntimeError('Expected ChatGPT 200 above 100 and aligned after the drop')
        qa('shot', args.output / 'popover-account-reordered-dark-2x.png', '--window', 'popover')

        qa('launch', *fixture, '--status-item')
        geometry = json.loads(qa('geometry', '--window', 'status'))
        label = next(row['title'] for row in geometry['geometry'] if row['role'] == 'AXImage')
        if 'ChatGPT 200' not in label or 'ChatGPT 100' not in label or label.index('ChatGPT 200') >= label.index('ChatGPT 100'):
            raise RuntimeError(f'Expected the status item to read ChatGPT 200 before 100: {label}')
        qa('shot', args.output / 'status-account-reordered-dark-2x.png', '--window', 'status')
        print(label)
    finally:
        qa('display', 'down')


if __name__ == '__main__':
    main()
