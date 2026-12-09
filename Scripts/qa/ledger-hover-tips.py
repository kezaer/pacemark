#!/usr/bin/env python3
"""Verify delayed Ledger tips using fixture-only mouse moves on the QA display."""
import argparse
import json
from pathlib import Path
import sys
import time

from display_session import DISPLAY_UNAVAILABLE
from rendered_matrix import DRIVER, HELPER, checked, command


def run(args):
    result = command(args)
    if result.returncode == DISPLAY_UNAVAILABLE:
        print(result.stderr.strip(), file=sys.stderr)
        raise SystemExit(DISPLAY_UNAVAILABLE)
    return checked(result)


def qa(*args):
    return run([DRIVER, *args])


def codex_controls():
    geometry = json.loads(qa('geometry', '--window', 'popover'))['geometry']
    card = next(i for i, node in enumerate(geometry) if node['id'] == 'popover.card.codex#0')
    heading = next(node['title'] for node in geometry if node['parent'] == card and node['id'] == 'pds.card.title')
    descendants = {card}
    for i, node in enumerate(geometry):
        if node['parent'] in descendants:
            descendants.add(i)
    nodes = [geometry[i] for i in sorted(descendants)]
    chip = next(node for node in nodes if node['id'] == 'ledger.bankedResets' and node['role'] == 'AXButton')
    reading = next(node for node in nodes if node['title'].startswith('5h, ') and ', resets in ' in node['title'])
    return heading, chip, reading


def capture(image):
    qa('shot', image, '--window', 'popover')
    return json.loads(image.with_suffix('.capture.json').read_text())


def tip_frames(capture_data):
    x, y, width, height = capture_data['sourcePoints']
    for window in capture_data['fixtureWindows']:
        left, top, w, h = window['frame']
        if w < width and h < height and x <= left <= x + width - w and y <= top <= y + height - h:
            yield (left - x, top - y, w, h)


def verify_tip(output, name, x, y, expected):
    qa('mouse', 'move', str(x), str(y))
    time.sleep(.65)
    image = output / f'{name}.png'
    metadata = capture(image)
    frames = list(tip_frames(metadata))
    if len(frames) != 1:
        raise RuntimeError(f'{name}: expected one visible tip panel, found {frames}')
    width, height = metadata['sourcePoints'][2:]
    left, top, w, h = frames[0]
    words = json.loads(checked(command([HELPER, 'words-fast', image])))
    tip = ' '.join(word['text'] for word in words
                   if left < (word['x'] + word['w'] / 2) * width < left + w
                   and top < (word['y'] + word['h'] / 2) * height < top + h)
    if any(fragment not in tip for fragment in expected):
        raise RuntimeError(f'{name}: expected {expected!r} in the visible tip, read {tip!r}')
    print(f'{name}: {tip}', flush=True)


def verify_header_tip(output):
    qa('launch', '--scenario', 'ledger-chip-centering', '--appearance', 'dark', '--popover', '--provider-reorder')
    geometry = json.loads(qa('geometry', '--window', 'popover'))['geometry']
    heading = next(node for node in geometry
                   if node['id'] == 'pds.card.title' and node['title'].startswith('X Subscription,'))
    verify_tip(output, 'dark-x-subscription-header',
               heading['x'] + heading['w'] / 2, heading['y'] + heading['h'] / 2,
               ('Usage reported', 'Grok chat usage.'))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    output = parser.parse_args().output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    qa('display', 'up')
    run([HELPER, 'preflight'])
    for appearance in ('light', 'dark'):
        for layout, scenario, extra, count in (
            ('multi', 'banked-resets', ('--real-shape',), 3),
            ('single', 'ledger-reorder', (), 4),
        ):
            qa('launch', '--scenario', scenario, '--appearance', appearance, '--popover',
               '--provider-reorder', '--use-reset', *extra)
            heading, chip, reading = codex_controls()
            accounts = '4 accounts' if layout == 'multi' else '1 account'
            if not heading.endswith(f', {accounts}'):
                raise RuntimeError(f'Expected ChatGPT with {accounts}, found {heading!r}')
            banked_text = (f'{count} banked resets', 'Expires in:') if layout == 'multi' else (f'{count} banked resets',)
            verify_tip(output, f'{appearance}-{layout}-banked-resets',
                       chip['x'] + chip['w'] / 2, chip['y'] + chip['h'] / 2, banked_text)
            # The AX reading combines pace, percentage and reset. Its trailing ink is the countdown.
            verify_tip(output, f'{appearance}-{layout}-reset-time',
                       reading['x'] + reading['w'] - 6, reading['y'] + reading['h'] / 2, ('Resets in', ':'))
            qa('mouse', 'move', '2', '2')
            if list(tip_frames(capture(output / f'{appearance}-{layout}-pointer-away.png'))):
                raise RuntimeError(f'{appearance}-{layout}: tip stayed open after leaving the countdown')
    verify_header_tip(output)


if __name__ == '__main__':
    main()
