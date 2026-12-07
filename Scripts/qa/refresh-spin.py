#!/usr/bin/env python3
r"""Measure Refresh on the separate 2x QA display.

Run from the checkout:
    Scripts/build-app.sh demo
    PACEMARK_QA_SOURCE_APP="$PWD/Pacemark Demo.app" \
        Scripts/check-test-preferences.sh --allow-qa-profile Scripts/qa/pacemark-qa run -- \
        python3 -B Scripts/qa/refresh-spin.py .build/qa/refresh-spin
"""

import argparse
from itertools import combinations
import json
from math import atan2, cos, degrees, floor, hypot, pi, sin
from pathlib import Path
from statistics import median, quantiles
import subprocess
import sys

from display_session import DISPLAY_UNAVAILABLE
from rendered_matrix import DRIVER, HELPER, checked, command


CROP_SIZE = 40  # pixels at 2x, around the centre of the 40-point hit target
MAX_DRIFT = 1  # pixels at 2x


def run(*args, timeout=45):
    result = command(args, timeout=timeout)
    if result.returncode == DISPLAY_UNAVAILABLE:
        print(result.stderr.strip(), file=sys.stderr)
        raise SystemExit(DISPLAY_UNAVAILABLE)
    return checked(result)


def circle(points):
    # Least-squares circle through the selected inner-edge points.
    mx = sum(x for x, _ in points) / len(points)
    my = sum(y for _, y in points) / len(points)
    shifted = [(x - mx, y - my) for x, y in points]
    xx = sum(x * x for x, _ in shifted)
    xy = sum(x * y for x, y in shifted)
    yy = sum(y * y for _, y in shifted)
    determinant = xx * yy - xy * xy
    if determinant <= 0:
        return None
    rhs_x = sum(x * (x*x + y*y) for x, y in shifted) / 2
    rhs_y = sum(y * (x*x + y*y) for x, y in shifted) / 2
    cx = mx + (rhs_x * yy - rhs_y * xy) / determinant
    cy = my + (rhs_y * xx - rhs_x * xy) / determinant
    return cx, cy, sum(hypot(x - cx, y - cy) for x, y in points) / len(points)


def ring_measurement(pixels):
    size = CROP_SIZE
    middle = size / 2
    background = median(pixels[:size] + pixels[-size:])
    ink = [abs(background - value) for value in pixels]
    contrast = quantiles(ink, n=100)[97]
    threshold = contrast * .48

    def sample(x, y):
        ix, iy = floor(x), floor(y)
        dx, dy = x - ix, y - iy
        i = iy * size + ix
        top = ink[i] * (1 - dx) + ink[i + 1] * dx
        bottom = ink[i + size] * (1 - dx) + ink[i + size + 1] * dx
        return top * (1 - dy) + bottom * dy

    edges = []
    # Find the first ink edge along each ray. Interpolation resolves subpixel movement.
    for angle in range(120):
        dx, dy = cos(angle * pi / 60), sin(angle * pi / 60)
        previous = sample(middle + 3.75 * dx, middle + 3.75 * dy)
        if previous >= threshold:
            continue
        for step in range(16, 59):
            x, y = middle + dx * step / 4, middle + dy * step / 4
            value = sample(x, y)
            if value >= threshold:
                offset = (value - threshold) / (4 * (value - previous))
                edges.append((x - offset * dx, y - offset * dy))
                break
            previous = value

    def inliers(cx, cy, radius):
        return [(x, y) for x, y in edges if abs(hypot(x - cx, y - cy) - radius) <= .4]

    # The arrowhead and gap interrupt the circle. Fit to the largest set of agreeing rays.
    best = []
    for triplet in combinations(edges[::8], 3):
        fit = circle(triplet)
        if fit is None:
            continue
        cx, cy, radius = fit
        if 6 <= radius <= 11 and hypot(cx - middle, cy - middle) < 5:
            matches = inliers(cx, cy, radius)
            if len(matches) > len(best):
                best = matches
    if len(best) < 50:
        raise ValueError(f'Only {len(best)} rays agree on a refresh circle')
    cx, cy, radius = circle(inliers(*circle(best)))
    # The ink extending beyond the ring gives the arrowhead's direction.
    outer = [(i % size - cx, i // size - cy, value) for i, value in enumerate(ink)
             if value >= threshold and hypot(i % size - cx, i // size - cy) > radius + 3.5]
    angle = degrees(atan2(sum(y * mass for _, y, mass in outer), sum(x * mass for x, _, mass in outer))) % 360
    return {'center': (cx, cy), 'contrast': contrast, 'angle': angle}


def capture(output, appearance, reduce_motion):
    def qa(*args):
        return run(DRIVER, *args)

    name = appearance + ('-reduce-motion' if reduce_motion else '')
    qa('launch', '--scenario', 'multi-20', '--appearance', appearance, '--popover', '--long-lists', 'scroll',
       '--summary-slots', 'off', 'off', *(['--reduce-motion'] if reduce_motion else []))
    geometry = json.loads(qa('geometry', '--window', 'popover'))['geometry']
    button = next(node for node in geometry if node['id'] == 'popover.footer.refresh')

    def measure(stem):
        image = output / f'{name}-{stem}.png'
        qa('shot', image, '--window', 'popover')
        metadata = json.loads(image.with_suffix('.capture.json').read_text())
        if metadata['scale'] != 2:
            raise ValueError(f'{image.name}: expected a 2x capture')
        panel_x, panel_y, _, _ = metadata['panelPoints']
        x = round(2 * (panel_x + button['x'] + button['w'] / 2 + 1)) - CROP_SIZE // 2
        y = round(2 * (panel_y + button['y'] + button['h'] / 2)) - CROP_SIZE // 2
        pixels = subprocess.check_output(['magick', image, '-crop', f'{CROP_SIZE}x{CROP_SIZE}+{x}+{y}',
                                          '+repage', '-colorspace', 'gray', '-depth', '8', 'gray:-'])
        if len(pixels) != CROP_SIZE ** 2:
            raise ValueError(f'{image.name}: refresh crop falls outside the panel')
        return ring_measurement(pixels)

    rest = measure('static')
    qa('ax', 'press', 'popover.footer.refresh', '--window', 'popover')
    frames = [measure(f'refresh-{i:02d}') for i in range(10 if reduce_motion else 24)]
    # The disabled glyph uses lighter ink in light mode and darker ink in dark mode.
    active = [frame for frame in frames if frame['contrast'] < .9 * rest['contrast']]
    centers = [frame['center'] for frame in [rest, *active]]
    drift = max((hypot(ax - bx, ay - by) for (ax, ay), (bx, by) in combinations(centers, 2)), default=0)
    phases = sorted(frame['angle'] for frame in active)
    gaps = [b - a for a, b in zip(phases, phases[1:] + [phases[0] + 360])] if phases else [360]
    phase_gap = max(gaps)
    results = {'static': rest, 'frames': frames, 'activeCount': len(active),
               'maxDriftPixels': drift, 'maxPhaseGapDegrees': phase_gap}
    (output / f'{name}.json').write_text(json.dumps(results, indent=2) + '\n')
    phase_pass = phase_gap >= 350 if reduce_motion else phase_gap <= 180
    passed = len(active) >= 4 and drift <= MAX_DRIFT and phase_pass
    print(f'{name} {"PASS" if passed else "FAIL"}: {len(active)} active frames, '
          f'{drift:.3f} px drift, {phase_gap:.0f}° largest phase gap', flush=True)
    return passed


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('output', type=Path)
    output = parser.parse_args().output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    run(DRIVER, 'display', 'up', '--scale', '2', timeout=180)
    run(HELPER, 'preflight')
    results = [capture(output, appearance, reduced)
               for appearance in ('light', 'dark') for reduced in (False, True)]
    return 0 if all(results) else 1


if __name__ == '__main__':
    sys.exit(main())
