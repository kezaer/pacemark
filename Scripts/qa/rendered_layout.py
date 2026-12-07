"""Measure composited fixture captures in device pixels."""
import argparse
from collections import Counter
import json
import math
from pathlib import Path
import statistics
import struct
import subprocess
import tempfile
import unicodedata
from layout_rules import ledger_rhythm_measurements

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / 'Tools/PacemarkQA/.build/debug/PacemarkQA'
TEXT = {'AXStaticText', 'AXHeading', 'AXLink', 'AXTextField', 'AXButton', 'AXMenuButton',
        'AXPopUpButton', 'AXCheckBox', 'AXRadioButton', 'AXSwitch'}
CONTROLS = TEXT - {'AXStaticText', 'AXHeading', 'AXLink'}
FADE_INSET = 12  # Ignore children behind the popover scroll fade when a viewport is clipped.
# The regular macOS checkbox bezel occupies 16 pt. The adjacent space is 4 pt or more.
CHECKBOX_BEZEL = 16
CHECKBOX_GAP = 4


def rect(node):
    return [node['x'], node['y'], node['w'], node['h']]


def right(box):
    return box[0] + box[2]


def bottom(box):
    return box[1] + box[3]


def contains(outer, inner, tolerance=0):
    return (outer[0] - tolerance <= inner[0] and outer[1] - tolerance <= inner[1]
            and right(outer) + tolerance >= right(inner) and bottom(outer) + tolerance >= bottom(inner))


def intersect(a, b):
    left, top = max(a[0], b[0]), max(a[1], b[1])
    return [left, top, min(right(a), right(b)) - left, min(bottom(a), bottom(b)) - top]


def normalized(s):
    words = ' '.join(unicodedata.normalize('NFC', s).split()).casefold()
    # Vision can transliterate the middle dot and ellipsis.
    return words.replace(' . ', ' · ').replace(' • ', ' · ').replace('...', '…')


class Raster:
    def __init__(self, path, scale):
        with path.open('rb') as image:
            header = image.read(24)
        if header[:16] != b'\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR':
            raise ValueError('Expected an original PNG capture')
        self.width, self.height = struct.unpack('>II', header[16:])
        self.scale = scale
        self.points = [0, 0, self.width / scale, self.height / scale]
        self.pixels = subprocess.check_output(
            ['magick', str(path), '-alpha', 'off', '-colorspace', 'sRGB', '-depth', '8', 'rgb:-'])
        if len(self.pixels) != self.width * self.height * 3:
            raise ValueError('Decoded raster size does not match PNG header')

    def pixel(self, x, y):
        index = (y * self.width + x) * 3
        return self.pixels[index:index + 3]

    def ink(self, box, substrate=None, threshold=30):
        scale = self.scale
        left, top = max(0, math.floor(box[0] * scale)), max(0, math.floor(box[1] * scale))
        end, floor = min(self.width, math.ceil(right(box) * scale)), min(self.height, math.ceil(bottom(box) * scale))
        if end <= left or floor <= top:
            return None, []
        x0, x1, y0, y1 = end, left, floor, top
        columns = [0] * (end - left)
        for y in range(top, floor):
            if substrate is not None:
                reference = self.pixel(min(self.width - 1, max(0, round(substrate * scale))), y)
            else:
                # On lightly textured materials, use the median of the row plus the
                # nearby space. A majority of the crop must be substrate.
                samples = [self.pixel(x, y) for x in range(max(0, left - 2), min(self.width, end + 2))]
                reference = [statistics.median(channel) for channel in zip(*samples)]
            for x in range(left, end):
                if max(abs(c - bg) for c, bg in zip(self.pixel(x, y), reference)) >= threshold:
                    x0, x1, y0, y1 = min(x, x0), max(x + 1, x1), min(y, y0), max(y + 1, y1)
                    columns[x - left] += 1
        return ([v / scale for v in (x0, y0, x1 - x0, y1 - y0)], columns[x0 - left:x1 - left]) if x1 > x0 else (None, [])


def mask_distance(actual, expected):
    if not actual or not expected or abs(len(actual) - len(expected)) > 2:
        return None
    # CoreText shapes the same face at the capture scale. A fractional origin
    # in the window can transfer edge coverage to the next device pixel.
    def error(shift):
        pairs = [(actual[i] if 0 <= i < len(actual) else 0,
                  expected[i - shift] if 0 <= i - shift < len(expected) else 0)
                 for i in range(min(0, shift), max(len(actual), len(expected) + shift))]
        return sum(abs(a - b) for a, b in pairs) / sum(max(a, b) for a, b in pairs)
    return min(error(shift) for shift in (-1, 0, 1))


def selected(node, matcher):
    return all(node.get(key) == value for key, value in matcher.items() if key not in ('titlePrefix', 'titleContains')) and (
        'titlePrefix' not in matcher or node['title'].startswith(matcher['titlePrefix'])
    ) and ('titleContains' not in matcher or matcher['titleContains'] in node['title'])


def typography(node, spec):
    name = node['id']
    if name.endswith('identity') or name in {'ledger.trailing.value', 'ledger.spend.name'}:
        size, weight = 13, 'semibold'
    elif node['role'] == 'AXHeading' or node['title'] in {'Account', 'Limit', 'Label', 'Now'}:
        size, weight = 11, 'semibold'
    elif name.startswith('ledger.') or name.startswith('popover.footer.'):
        size, weight = 11, 'regular'
    else:
        size, weight = 13, 'regular'
    return {'size': spec.get('size', size), 'weight': spec.get('weight', weight),
            'design': spec.get('design', 'system')}


def checkbox_label_frame(raster, frame):
    """Split a combined AX checkbox at the gap beside its painted bezel."""
    left, top, width, height = frame
    inset = CHECKBOX_BEZEL + CHECKBOX_GAP / 2
    pixel = 1 / raster.scale
    if width <= 2 * inset:
        return None
    candidates = []
    for side in ('left', 'right'):
        bezel_x = left if side == 'left' else right(frame) - inset
        gap_x = left + inset if side == 'left' else bezel_x
        bezel, columns = raster.ink([bezel_x, top, inset, height], substrate=gap_x)
        # A bezel is nearly square, with a bulk of pixels filling the rectangle.
        # Inspect the pixels independently of the writing direction of the label.
        if (bezel and abs(bezel[2] - CHECKBOX_BEZEL) <= pixel
                and abs(bezel[3] - CHECKBOX_BEZEL) <= pixel
                and sum(columns) >= bezel[2] * bezel[3] * raster.scale ** 2 * 0.65):
            reserved = CHECKBOX_BEZEL + CHECKBOX_GAP
            label_x = left + reserved if side == 'left' else left
            candidates.append(([label_x, top, width - reserved, height], side, gap_x))
    return candidates[0] if len(candidates) == 1 else None


def crop_words(image, box, scale, unpadded_edges=(), *, invert=False):
    # Give Vision enough substrate to recover glyphs touching the AX box.
    padding = 2 * scale
    left = max(0, math.floor(box[0] * scale) - (0 if 'left' in unpadded_edges else padding))
    top = max(0, math.floor(box[1] * scale) - padding)
    width = math.ceil(right(box) * scale) - left + (0 if 'right' in unpadded_edges else padding)
    height = math.ceil(bottom(box) * scale) - top + padding
    with tempfile.TemporaryDirectory() as directory:
        crop = Path(directory) / 'text.png'
        polarity = ['-alpha', 'off', '-negate'] if invert else []
        subprocess.run(['magick', str(image), '-crop', f'{width}x{height}{left:+d}{top:+d}',
                        '+repage', '-filter', 'Lanczos', '-resize', '300%', *polarity, str(crop)],
                       check=True, capture_output=True, timeout=5)
        return ' '.join(word['text'] for word in run_tool('words-fast', str(crop), timeout=5))


def baseline(ink, shape, tolerance):
    if not ink or not shape['ink']:
        return None
    _, lower, _, height = shape['ink']
    via_top = ink[1] + lower + height
    via_bottom = bottom(ink) + lower
    # A clipped descender, a wrapped line, or substrate contamination cannot
    # provide a reliable baseline. Both edges must agree with the shaped glyphs.
    if abs(via_top - via_bottom) > 2 * tolerance:
        return None
    return (via_top + via_bottom) / 2


def matches_ink_extent(ink, shape, tolerance):
    return (ink and shape['ink'] and abs(ink[2] - shape['ink'][2]) <= 2 * tolerance
            and baseline(ink, shape, tolerance) is not None)


def run_tool(*args, data=None, timeout=20, stderr=None):
    return json.loads(subprocess.check_output([HELPER, *args], input=data, text=True, timeout=timeout,
                                              stderr=stderr))


def measure(image, capture, ax, pose, *, archived=False):
    scale = capture['scale']
    if scale not in (1, 2):
        raise ValueError('Capture has no verified backing scale')
    raster = Raster(image, scale)
    if capture['captureSizePixels'] != [raster.width, raster.height]:
        raise ValueError('Capture dimensions disagree with metadata')
    if not archived:
        if capture['appearance'] != pose['appearance'] or capture['window'] != pose['window']:
            raise ValueError('Capture appearance or panel does not match the pose')
        if any(abs(a - b) > 1e-6 for a, b in zip(capture['sourcePoints'][2:], raster.points[2:])):
            raise ValueError('Capture dimensions disagree with the requested source rectangle and scale')
    tolerance = 1 / scale
    dx, dy = (0, 0) if archived else [value - origin for value, origin in zip(ax['origin'], capture['desktopOrigin'])]
    nodes = [{**node, 'x': node['x'] + dx, 'y': node['y'] + dy} for node in ax['geometry']]
    if not nodes:
        raise ValueError('Missing accessibility geometry')
    bounds = rect(nodes[0])
    if not contains(raster.points, bounds, tolerance):
        raise ValueError('Accessibility root does not fit the capture')
    if not archived and pose['window'] not in {'reset-confirmation', 'settings-confirmation', 'callout', 'comparison'}:
        if any(abs(a - b) > tolerance for a, b in zip(bounds, capture['panelPoints'])):
            raise ValueError('Accessibility geometry and panel frame disagree')

    failures = []
    if ax.get('windowActive'):
        failures.append('Fixture was active during the capture')
    expected_width = pose.get('width')
    if expected_width is not None:
        requested = expected_width + pose.get('widthStep', 0) * tolerance
        measured_width = capture.get('contentWidthPoints', bounds[2])
        if abs(measured_width - requested) > 0.01:
            failures.append(f'content width: expected {requested:g} pt, measured {measured_width:g} pt')
        if 'contentWidthPoints' in capture and abs(raster.points[2] - measured_width) > 0.01:
            failures.append(f'capture width {raster.points[2]:g} pt differs from the measured content width')

    def ancestor_indices(index):
        while (index := nodes[index]['parent']) >= 0:
            yield index

    def visible(index):
        box = rect(nodes[index])
        if not contains(raster.points, box, tolerance):
            return False
        if nodes[index]['role'] in {'AXPopover', 'AXSheet'}:
            return True
        for i in ancestor_indices(index):
            parent = nodes[i]
            if parent['role'] in {'AXPopover', 'AXSheet'}:
                # The AX hierarchy attaches these surfaces to their opener, but
                # they paint in a separate opaque window beyond its scroll view.
                return contains(rect(parent), box, tolerance)
            if parent['role'] == 'AXScrollArea':
                viewport = rect(parent)
                if parent['id'] == 'popover.cards':
                    if any(nodes[j]['parent'] == i and bottom(rect(nodes[j])) > bottom(viewport) + tolerance
                           for j in range(i + 1, len(nodes))):
                        viewport[3] -= FADE_INSET
                if not contains(viewport, box, tolerance):
                    return False
        return True

    # AX identifiers can repeat in several cards. Scope them to the parent
    # layout path and number identical siblings in tree order.
    counters = Counter()
    paths = []
    for node in nodes:
        parent = paths[node['parent']] if node['parent'] >= 0 else ''
        name = node['id'] or node['role']
        counters[parent, name] += 1
        paths.append(f'{parent}/{name}[{counters[parent, name]}]')

    targets = {}
    fit_specs = {}
    for name, spec in pose.get('targets', {}).items():
        indices = [i for i, node in enumerate(nodes) if visible(i) and selected(node, spec['match'])]
        if 'inside' in spec:
            indices = [i for i in indices if any(selected(nodes[p], spec['inside']) for p in ancestor_indices(i))]
        if 'pick' in spec:
            indices = indices[spec['pick']:spec['pick'] + 1]
        if (count := spec.get('count')) is not None:
            if len(indices) != count:
                failures.append(f'{name}: expected {count} visible targets, found {len(indices)}')
        elif not indices:
            failures.append(f'{name}: target missing or outside the opaque viewport')
        targets[name] = indices
        if 'fit' in spec:
            fit_specs.update({i: spec['fit'] for i in indices})

    targets_by_index = {}
    for name, indices in targets.items():
        for index in indices:
            targets_by_index.setdefault(index, []).append(name)

    words = run_tool('words-fast', str(image)) if min(raster.width, raster.height) > 2 else []

    def recognized(box, observations):
        # Word centers cope with Vision boxes including a glyph's antialiasing.
        return ' '.join(word['text'] for word in observations if contains(
            box, [(word['x'] + word['w'] / 2) * raster.points[2],
                  (word['y'] + word['h'] / 2) * raster.points[3], 0, 0], tolerance / 2))

    rows = []
    fonts = []
    for i, node in enumerate(nodes):
        if not visible(i) or (node['role'] not in TEXT and i not in fit_specs):
            continue
        match = fit_specs.get(i, {})
        title = match.get('full', node['value'] if node['role'] == 'AXTextField' and node['value'] else node['title'])
        if separator := match.get('fullAfter'):
            title = title.partition(separator)[2]
        if not title:
            continue
        font = typography(node, match)
        forms = [title, *([match['compact']] if 'compact' in match else [])]
        fonts.extend({'text': text, 'maskScale': scale if i in fit_specs else None, **font} for text in forms)
        rows.append((i, node, match, forms, font))
    shaped = iter(run_tool('text-metrics', data=json.dumps(fonts)))
    text = {}
    for i, node, spec, forms, font in rows:
        shape, *compact = [next(shaped) for _ in forms]
        box = rect(node)
        card = next((nodes[p] for p in ancestor_indices(i)
                     if nodes[p]['id'] == 'pds.card' or nodes[p]['id'].startswith('popover.card.')), None)
        substrate = card['x'] + 7 if card and box[0] >= card['x'] + 9 and node['role'] not in CONTROLS else None
        threshold = spec.get('inkThreshold', 30)
        unpadded_edges = ()
        label_frame = node.get('labelFrame')
        if label_frame:
            label_frame = [label_frame[0] + dx, label_frame[1] + dy, *label_frame[2:]]
        if label_frame and contains(raster.points, label_frame, tolerance):
            paint_box = label_frame
            unpadded_edges = ('left', 'right')
        elif spec.get('checkboxLabel'):
            label = checkbox_label_frame(raster, box)
            if label:
                paint_box, accessory_side, substrate = label
                unpadded_edges = (accessory_side,)
                # Match the Core Text mask to the strokes through the dark
                # popover's antialiased halo. Keep the same extent and mask gates.
                threshold = 76
            else:
                failures.append(f'{"/".join(targets_by_index[i])}: could not isolate the checkbox label from its bezel')
                paint_box = [*box[:2], 0, box[3]]
        else:
            paint_box = [*box[:2], box[2] - spec.get('reservedWidth', 0), box[3]]
        width = paint_box[2]
        if spec.get('nativeEditor'):
            # The small NSTextField's painted bezel is separate from its text.
            # Sample unused editor interior on the same scanline.
            paint_box = [box[0] + 4, box[1] + 3, width - 4, box[3] - 6]
            substrate = right(box) - 10
            threshold = 45
        elif spec.get('plainMenuLabel'):
            # The preceding column gap shares the borderless menu's background.
            # The label itself can fill most of the crop at 1x.
            substrate = box[0] - 3
        ink, projection = raster.ink(paint_box, substrate, threshold)
        ocr = recognized(paint_box, words)
        reveal = spec.get('reveal', 'none')
        ax_range = node.get('visibleCharacterRange')
        ax_complete = ax_range is None or ax_range == [0, len(forms[0].encode('utf-16-le')) // 2]
        exact = [normalized(ocr) == normalized(form) for form in forms]
        single_line = spec.get('singleLine', True)
        max_height = math.ceil(font['size'] * 1.27) + tolerance
        full_ink_width = shape['ink'][2] if shape['ink'] else 0
        ink_matches = matches_ink_extent(ink, shape, tolerance)
        distance = mask_distance(projection, shape.get('columnCoverage'))
        compact_distance = mask_distance(projection, compact[0].get('columnCoverage')) if compact else None
        # Ask the slower reader only for targets whose allocation could fit.
        # Poses with severely truncated paint still produce diagnostics promptly.
        measured_height = ink[3] if node['role'] in CONTROLS and ink else box[3]
        line_fits = not single_line or measured_height <= max_height
        wide_enough = full_ink_width <= width + tolerance and line_fits
        if i in fit_specs and not any(exact) and (wide_enough or compact):
            recognition_box = paint_box
            if spec.get('nativeEditor') and ink_matches:
                # Keep the entire painted label with a small border. A wide
                # blank editor can drown out the characters in Vision's crop.
                recognition_box = intersect(paint_box, [ink[0] - 2, ink[1] - 2, ink[2] + 4, ink[3] + 4])
            # Vision can misread light glyphs on dark material. Invert the same crop
            # for a second pass and still require an exact text match.
            polarities = (False, True) if capture.get('appearance') == 'NSAppearanceNameDarkAqua' else (False,)
            for invert in polarities:
                try:
                    second_read = crop_words(image, recognition_box, scale, unpadded_edges, invert=invert)
                except (subprocess.SubprocessError, ValueError):
                    continue
                second_match = [normalized(second_read) == normalized(form) for form in forms]
                if any(second_match):
                    ocr, exact = second_read, second_match
                    break
        if ink and exact[0] and ax_complete and line_fits:
            mode = 'full'
        elif ink and compact and exact[1] and line_fits:
            mode = 'compact'
        elif (i not in fit_specs and node['role'] not in CONTROLS and ink_matches and ax_complete
              and box[3] <= max_height and full_ink_width <= width + tolerance):
            mode = 'full (painted extent)'
        elif (distance is not None and distance <= 0.25 and ink_matches and ax_complete
              and line_fits and full_ink_width <= width + tolerance):
            mode = 'full (glyph mask)'
        elif (compact_distance is not None and compact_distance <= 0.25 and line_fits
              and matches_ink_extent(ink, compact[0], tolerance) and compact[0]['ink'][2] <= width + tolerance):
            mode = 'compact (glyph mask)'
        elif not ink:
            mode = 'unpainted'
        elif not ax_complete or (single_line and box[3] > max_height and node['role'] not in CONTROLS):
            mode = 'fragment'
        elif single_line and full_ink_width > width + tolerance:
            mode = 'fragment'
        else:
            mode = 'unverified'
        if i in fit_specs and mode not in {'full', 'compact', 'full (glyph mask)', 'compact (glyph mask)'}:
            # A tooltip assertion cannot be inferred from an AX title.
            failures.append(f'{"/".join(targets_by_index[i])}: {forms[0]!r} is {mode} '
                            f'(advance {shape["advance"]:.2f} pt, allocation {width:.2f} pt, paint OCR {ocr!r})')
        elif i not in fit_specs and node['role'] == 'AXStaticText' and not ax_complete and ink:
            failures.append(f'{paths[i]}: {forms[0]!r} has partial paint and a partial AX character range')
        painted_shape = compact[0] if mode.startswith('compact') else shape
        base = baseline(ink, painted_shape, tolerance)
        text[i] = {'fixtureID': paths[i], 'targets': targets_by_index.get(i, []), 'full': forms[0],
                   'axLabel': node['title'], 'compact': forms[1] if compact else None, 'font': {**font, 'name': shape['font']},
                   'advance': shape['advance'], 'compactAdvance': compact[0]['advance'] if compact else None,
                   'allocatedWidth': width, 'frame': box, 'textFrame': paint_box, 'ink': ink, 'ocr': ocr,
                   'mode': mode, 'maskDistance': compact_distance if mode.startswith('compact') else distance,
                   'capTop': base - painted_shape['capHeight'] if base is not None else None,
                   'baseline': base, 'reveal': reveal, 'checked': i in fit_specs, 'axVisibleRange': ax_range}

    for index in fit_specs.keys() - text.keys():
        failures.append(f'{"/".join(targets_by_index[index])}: no text to measure')
    measurements = []
    for rule in pose.get('rules', []):
        name = rule['id']
        if rule['kind'] == 'providerTableRails':
            failure_count = len(failures)
            peak = 0
            tracks_by_card = {}
            card_id = rule.get('cardID', 'pds.card')
            for column in rule['targets']:
                indices = targets[column]
                minimum = rule.get('minimumCards', 2)
                if len(indices) < minimum:
                    failures.append(f'{name}: expected {minimum} or more visible {column} heading tracks')
                    continue
                boxes = [rect(nodes[i]) for i in indices]
                peak = max(peak, max(box[0] for box in boxes) - min(box[0] for box in boxes),
                           max(map(right, boxes)) - min(map(right, boxes)))
                for i, box in zip(indices, boxes):
                    card = next((j for j in ancestor_indices(i) if nodes[j]['id'] == card_id), None)
                    tracks = tracks_by_card.setdefault(card, {})
                    if column in tracks:
                        failures.append(f'{name}: duplicate {column} track in a provider card')
                    tracks[column] = box
            for card, tracks in tracks_by_card.items():
                if card is None or tracks.keys() != set(rule['targets']):
                    failures.append(f'{name}: incomplete heading tracks in a provider card')
                    continue
                card_box = rect(nodes[card])
                left, trailing = card_box[0] + rule['inset'], right(card_box) - rule['inset']
                heading_bottom = max(map(bottom, tracks.values()))
                divider = next((rect(node) for i, node in enumerate(nodes)
                                if node['id'] == 'pds.divider' and node['y'] >= heading_bottom
                                and card in ancestor_indices(i)), None)
                if divider is None:
                    failures.append(f'{name}: missing header divider')
                    continue
                peak = max(peak, abs(min(box[0] for box in tracks.values()) - left),
                           abs(max(map(right, tracks.values())) - trailing),
                           abs(divider[0] - left), abs(right(divider) - trailing))
            for key, (start, end) in rule.get('cells', {}).items():
                for i in targets[key]:
                    card = next((j for j in ancestor_indices(i) if nodes[j]['id'] == card_id), None)
                    tracks = tracks_by_card.get(card, {})
                    if start not in tracks or end not in tracks:
                        failures.append(f'{name}: missing heading tracks for {key}')
                        continue
                    box = rect(nodes[i])
                    peak = max(peak, abs(box[0] - tracks[start][0]), abs(right(box) - right(tracks[end])))
            if peak > 0.5:
                failures.append(f'{name}: maximum edge difference {peak:.2f} pt exceeds 0.5 pt')
            measurements.append({'rule': name, 'points': [peak], 'pass': len(failures) == failure_count})
            continue
        if any(len(targets[key]) != 1 for key in rule['targets']):
            failures.append(f'{name}: expected one visible target for each measurement edge')
            continue
        ids = [targets[key][0] for key in rule['targets']]
        boxes = [rect(nodes[i]) for i in ids]
        if rule['kind'] == 'opticalInsets':
            card_box = boxes[0]
            leading = text.get(ids[1], {})
            trailing = text.get(ids[2], {})
            cap_top, base = leading.get('capTop'), trailing.get('baseline')
            if cap_top is None or base is None:
                failures.append(f'{name}: could not project cap and baseline from both painted targets')
                continue
            top = min(cap_top, boxes[3][1]) if len(boxes) == 4 else cap_top
            values = [top - card_box[1], bottom(card_box) - base]
            expected = rule['inset']
            passes = abs(values[0] - values[1]) <= tolerance + 1e-6 and all(
                abs(value - expected) <= tolerance + 1e-6 for value in values)
        elif rule['kind'] == 'ledgerRhythm':
            try:
                rhythm = ledger_rhythm_measurements(ax['geometry'], rule['fixture'], scale)
            except (ValueError, KeyError) as error:
                failures.append(f'{name}: {error}')
                continue
            measurements.extend(rhythm)
            failures.extend(f'{item["rule"]}: measured {item["points"][0]:g} pt at {scale}x'
                            for item in rhythm if not item['pass'])
            continue
        elif rule['kind'] == 'leadingRail':
            painted = [text.get(i, {}).get('ink') for i in ids]
            if any(value is None for value in painted):
                failures.append(f'{name}: missing painted rail')
                continue
            values = [value[0] for value in painted]
            passes = max(values) - min(values) <= tolerance + 1e-6
        elif rule['kind'] == 'tableColumnPair':
            first_heading, second_heading, first_cell, second_cell, *accessories = boxes
            gap = second_cell[0] - max(map(right, [first_cell, *accessories]))
            alignment = [abs(first_heading[0] - first_cell[0]), abs(second_heading[0] - second_cell[0])]
            alignment.extend(abs((cell[1] + cell[3] / 2) - (first_cell[1] + first_cell[3] / 2))
                             for cell in accessories)
            values = [gap, *alignment]
            passes = gap + tolerance >= rule['minimum'] and max(alignment) <= 1
        elif rule['kind'] == 'inlineTableRows':
            heading, first_row, second_row, first_label, second_label = boxes
            pitch = second_row[1] - first_row[1]
            vertical = [abs((row[1] + row[3] / 2) - (label[1] + label[3] / 2))
                        for row, label in ((first_row, first_label), (second_row, second_label))]
            horizontal = [abs(heading[0] - label[0]) for label in (first_label, second_label)]
            values = [pitch, *vertical, *horizontal]
            passes = abs(pitch - rule['pitch']) <= tolerance and max(vertical + horizontal) <= 1
        elif rule['kind'] == 'dividerClearance':
            divider, _ = boxes
            ink = text.get(ids[1], {}).get('ink')
            if ink is None:
                failures.append(f'{name}: missing painted text')
                continue
            values = [max(ink[1] - bottom(divider), divider[1] - bottom(ink))]
            passes = values[0] + tolerance >= rule['minimum']
        elif rule['kind'] == 'footerInsets':
            try:
                footer = run_tool('ledger-footer', str(image), '-', str(scale), '--json',
                                  data=json.dumps({'geometry': nodes}), stderr=subprocess.PIPE)
            except subprocess.CalledProcessError as error:
                failures.append(f'{name}: {error.stderr.strip()}')
                continue
            measurements.append({'rule': name, 'points': footer['plateGaps'] + footer['sideInsets'],
                                 'pass': not footer['violations'], **footer})
            failures.extend(f'{name}: {violation}' for violation in footer['violations'])
            continue
        elif rule['kind'] == 'paintPresent':
            ink, _ = raster.ink(boxes[0])
            values = ink or []
            passes = ink is not None
        elif rule['kind'] == 'widthRange':
            values = [boxes[0][2]]
            passes = rule.get('minimum', 0) - tolerance <= values[0] <= rule.get('maximum', float('inf')) + tolerance
        elif rule['kind'] == 'equalGaps':
            outer, inner = boxes
            values = [inner[0] - outer[0], inner[1] - outer[1], right(outer) - right(inner)]
            passes = max(values) - min(values) <= tolerance + 1e-6
        else:
            raise ValueError(f'Unknown pixel rule {rule["kind"]}')
        measurements.append({'rule': name, 'points': values, 'pass': passes})
        if not passes:
            failures.append(f'{name}: measured {", ".join(f"{v:.2f}" for v in values)} pt '
                            f'with {tolerance:g} pt tolerance')
    for i, node in enumerate(nodes):
        node['fixtureID'] = paths[i]
        if node['role'] in CONTROLS and visible(i):
            node['hitArea'] = rect(node)
    return {'capture': capture, 'oneDevicePixelInPoints': tolerance, 'geometry': nodes,
            'targets': {key: [paths[i] for i in indices] for key, indices in targets.items()},
            'text': list(text.values()), 'measurements': measurements, 'violations': failures}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('image', type=Path)
    parser.add_argument('ax', type=Path)
    parser.add_argument('pose', type=Path)
    parser.add_argument('--archived-scale', type=int, choices=[1, 2])
    args = parser.parse_args()
    ax, pose = (json.loads(p.read_text()) for p in (args.ax, args.pose))
    if args.archived_scale:
        capture = {'scale': args.archived_scale, 'captureSizePixels': [
            round(n * args.archived_scale) for n in rect(ax['geometry'][0])[2:]], 'archived': True}
    else:
        capture = json.loads(args.image.with_suffix('.capture.json').read_text())
    result = measure(args.image, capture, ax, pose, archived=bool(args.archived_scale))
    print(json.dumps(result, indent=2, ensure_ascii=False))
    return 2 if result['violations'] else 0


if __name__ == '__main__':
    raise SystemExit(main())
