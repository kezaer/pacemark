#!/usr/bin/env python3
"""Regression cases for pixel evidence, scale and OCR stability."""
from itertools import combinations
import json
import math
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

from display_session import QA_TIMED_OUT, QATimeout, ready_line
from rendered_fixtures import STATUS_TUNING, live_tuning, manifest, meter_targets
from rendered_layout import baseline, mask_distance, measure, normalized, run_tool
from rendered_matrix import APPEARANCE, capture_case, capture_deadline, finish_live, run_scale, select_profile


class RenderedLayoutTests(unittest.TestCase):
    def test_pixel_baseline_is_independent_of_descender(self):
        regular = {'ink': [0, 0, 10, 7]}
        descender = {'ink': [0, -2, 10, 9]}
        for scale in (1, 2):
            self.assertEqual(baseline([0, 5, 10, 7], regular, 1 / scale), 12)
            self.assertEqual(baseline([0, 5, 10, 9], descender, 1 / scale), 12)
            self.assertIsNone(baseline([0, 5, 10, 22], descender, 1 / scale))

    def test_glyph_mask_distinguishes_same_width_fragment(self):
        full = [7, 3, 2, 6, 1, 4, 3]
        fragment = [3, 1, 3, 1, 3, 1, 3]
        self.assertEqual(mask_distance([0, *full], full), 0)
        self.assertGreater(mask_distance(fragment, full), 0.25)
        self.assertIsNone(mask_distance(full[:3], full))

    def test_shared_footer_check_rejects_plate_shift_of_two_backing_pixels(self):
        geometry = [
            {'id': '', 'x': 0, 'y': 0, 'w': 80, 'h': 80},
            {'id': 'popover.cards', 'x': 8, 'y': 8, 'w': 64, 'h': 32},
            {'id': 'popover.card.fixture', 'x': 8, 'y': 8, 'w': 64, 'h': 32},
            {'id': 'popover.footer.refresh', 'x': 8, 'y': 40, 'w': 20, 'h': 40},
            {'id': 'popover.footer.settings', 'x': 32, 'y': 40, 'w': 40, 'h': 40},
        ]
        for scale in (1, 2):
            with self.subTest(scale=scale), tempfile.TemporaryDirectory() as tmp:
                width, height = 80 * scale, 84 * scale
                image = Path(tmp) / 'footer.png'
                for shift in (0, 2):
                    pixels = bytearray([128]) * (width * height)
                    for y in range(48 * scale + shift, 72 * scale + shift):
                        pixels[y * width + 40 * scale:y * width + 64 * scale] = bytes([96]) * (24 * scale)
                    pgm = f'P5\n{width} {height}\n255\n'.encode() + pixels
                    subprocess.run(['magick', 'pgm:-', str(image)], input=pgm, check=True)
                    result = run_tool('ledger-footer', str(image), '-', str(scale), '--json',
                                      data=json.dumps({'geometry': geometry}))
                    self.assertEqual(result['plateGaps'], [8 + shift / scale, 8 - shift / scale])
                    self.assertEqual(result['sideInsets'], [8, 8])
                    self.assertEqual(bool(result['violations']), bool(shift))

    def test_full_ax_value_is_insufficient_when_paint_is_fragment(self):
        with patch('rendered_layout.Raster') as raster, patch('rendered_layout.run_tool') as helper:
            raster.return_value.width, raster.return_value.height = 100, 100
            raster.return_value.points = [0, 0, 100, 100]
            raster.return_value.ink.return_value = ([10, 30, 3, 8], [3, 7, 2])
            helper.side_effect = [[], [{'font': 'test', 'advance': 45, 'ink': [0, 0, 43, 8], 'capHeight': 8},
                                       {'font': 'test', 'advance': 55, 'ink': [0, 0, 53, 9], 'capHeight': 9}]]
            nodes = [{'id': '', 'title': 'QA Settings', 'parent': -1, 'role': 'AXWindow',
                      'x': 0, 'y': 0, 'w': 100, 'h': 100}]
            for title in ('Account', 'Personal'):
                nodes.append({'id': '', 'title': title, 'value': title, 'parent': 0, 'role': 'AXStaticText',
                              'x': 10, 'y': 20, 'w': 4, 'h': 14, 'visibleCharacterRange': [0, len(title)]})
            capture = {'scale': 1, 'captureSizePixels': [100, 100]}
            expected = ('meter-table.account-heading', 'meter-table.first-name')
            pose = {'targets': {key: meter_targets()[key] for key in expected}}
            result = measure(Path('synthetic.png'), capture, {'geometry': nodes}, pose, archived=True)
            self.assertEqual([item['mode'] for item in result['text']], ['fragment', 'fragment'])
            self.assertEqual(len(result['violations']), 2)

    def test_table_column_rule_rejects_collisions_and_misaligned_headings(self):
        with patch('rendered_layout.Raster') as raster, patch('rendered_layout.run_tool', return_value=[]):
            raster.return_value.width = raster.return_value.height = 100
            raster.return_value.points = [0, 0, 100, 100]
            ids = ['account-heading', 'limit-heading', 'account', 'limit']
            capture = {'scale': 1, 'captureSizePixels': [100, 100]}
            pose = {'targets': {key: {'match': {'id': key}} for key in ids},
                    'rules': [{'id': 'columns', 'kind': 'tableColumnPair', 'minimum': 8, 'targets': ids}]}
            for gap, heading_shift, passes in [(8, 0, True), (0, 0, False), (8, 2, False)]:
                with self.subTest(gap=gap, heading_shift=heading_shift):
                    nodes = [{'id': '', 'role': 'AXWindow', 'parent': -1, 'x': 0, 'y': 0, 'w': 100, 'h': 100}]
                    nodes.extend({'id': key, 'role': 'AXGroup', 'parent': 0, 'x': x, 'y': y, 'w': 24, 'h': 12}
                                 for key, x, y in zip(ids, [10, 34 + gap + heading_shift, 10, 34 + gap], [8, 8, 28, 28]))
                    result = measure(Path('synthetic.png'), capture, {'geometry': nodes}, pose, archived=True)
                    self.assertEqual(result['measurements'][0]['pass'], passes)

    def measure_checkbox(self, title, *, mirrored, clip=0):
        for scale in (1, 2):
            with self.subTest(scale=scale), tempfile.TemporaryDirectory() as tmp:
                probe = {'text': title, 'maskScale': scale, 'size': 13, 'weight': 'regular', 'design': 'system'}
                shape, = run_tool('text-metrics', data=json.dumps([probe]))
                projection = shape['columnCoverage']
                row_width = math.ceil(shape['advance']) + 30
                width, height = (row_width + 24) * scale, 40 * scale
                pixels = bytearray([255]) * (width * height)

                def paint(x, y, columns, ink_height=None):
                    for dx, count in enumerate(columns):
                        offset = ink_height - count if dx == 0 and ink_height is not None else 0
                        for dy in range(count):
                            pixels[(y + offset + dy) * width + x + dx] = 0

                bezel_x = row_width - 4 if mirrored else 12
                paint(bezel_x * scale, 12 * scale, [16 * scale] * (16 * scale))
                # The label uses the native visual order, right-aligned when mirrored.
                # A clipped label keeps its full AX value and frame.
                actual = projection[clip * scale:] if mirrored else projection[:len(projection) - clip * scale]
                x = (bezel_x - 5) * scale - len(actual) if mirrored else 33 * scale
                paint(x, 13 * scale, actual, round(shape['ink'][3] * scale))
                image = Path(tmp) / 'checkbox.png'
                pgm = f'P5\n{width} {height}\n255\n'.encode() + pixels
                subprocess.run(['magick', 'pgm:-', str(image)], input=pgm, check=True)
                nodes = [
                    {'id': '', 'role': 'AXWindow', 'title': '', 'parent': -1,
                     'x': 0, 'y': 0, 'w': width / scale, 'h': height / scale},
                    {'id': 'account', 'role': 'AXCheckBox', 'title': title, 'parent': 0,
                     'x': 12, 'y': 12, 'w': row_width, 'h': 16},
                ]
                capture = {'scale': scale, 'captureSizePixels': [width, height]}
                pose = {'targets': {'account': {'match': {'id': 'account'}, 'fit': {'checkboxLabel': True}}}}
                with patch('rendered_layout.crop_words', return_value=''), patch('rendered_layout.run_tool') as helper:
                    helper.side_effect = [[], [shape]]
                    result = measure(image, capture, {'geometry': nodes}, pose, archived=True)
                row, = result['text']
                self.assertEqual(row['textFrame'], [12 if mirrored else 32, 12, row_width - 20, 16])
                if clip:
                    self.assertNotEqual(row['mode'], 'full (glyph mask)')
                    self.assertEqual(len(result['violations']), 1)
                else:
                    self.assertEqual(row['mode'], 'full (glyph mask)', row)
                    self.assertEqual(result['violations'], [])

    def test_full_rtl_checkbox_label_passes(self):
        self.measure_checkbox('مختبر الأبحاث · research.example.test', mirrored=True)

    def test_clipped_rtl_checkbox_label_fails_with_full_ax_value(self):
        self.measure_checkbox('مختبر الأبحاث · research.example.test', mirrored=True, clip=15)

    def test_full_ltr_label_with_adjacent_checkbox_passes(self):
        self.measure_checkbox('Personal research account', mirrored=False)

    def test_manifest_covers_all_tuning_pairs(self):
        cases = manifest()
        self.assertIn('settings-menuBar-720-normal-top', {case['id'] for case in cases})
        pairwise = list(live_tuning())
        for i, j in combinations(range(len(STATUS_TUNING)), 2):
            self.assertEqual({(tuning[i], tuning[j]) for tuning in pairwise},
                             {(a, b) for a in STATUS_TUNING[i] for b in STATUS_TUNING[j]})

    def test_smoke_is_a_bounded_subset_of_the_full_manifest(self):
        cases = manifest()
        smoke = select_profile(cases, 'smoke')
        self.assertLessEqual(len(smoke) * 2 * len(APPEARANCE), 84)
        self.assertLess(len(smoke), len(cases))
        with self.assertRaisesRegex(ValueError, 'Smoke poses missing'):
            select_profile([], 'smoke')

    def test_partial_readiness_line_has_a_deadline(self):
        with subprocess.Popen(['/bin/sh', '-c', "printf partial; exec sleep 5"],
                              stdout=subprocess.PIPE) as child:
            try:
                with patch('display_session.READINESS_TIMEOUT', 0.05):
                    with self.assertRaisesRegex(QATimeout, 'complete readiness line'):
                        ready_line(child)
            finally:
                child.terminate()

    def test_capture_deadline_interrupts_measurement(self):
        with self.assertRaisesRegex(QATimeout, 'Capture and measurement exceeded'):
            with capture_deadline(0.02):
                time.sleep(1)

    def test_settings_capture_waits_for_the_pane_accessibility_tree(self):
        case = next(case for case in manifest() if case['id'] == 'settings-menuBar-800-normal-top')
        chrome = {'geometry': [{'role': 'AXWindow'}, {'role': 'AXGroup', 'subrole': 'AXHostingView'}]}
        scroll = {'role': 'AXScrollArea', 'id': 'settings.scroll'}
        heading = {'id': 'settings.paneTitle', 'role': 'AXHeading'}
        wrong_pane = {'geometry': [*chrome['geometry'], scroll, {**heading, 'title': 'General'}]}
        ready = {'geometry': [*chrome['geometry'], scroll, {**heading, 'title': 'Menu Bar'}]}

        for snapshots, final, violations in (
            ([chrome, wrong_pane, ready], ready, []),
            ([chrome, chrome], chrome, ['pane-scroll: target missing or outside the opaque viewport']),
        ):
            with self.subTest(violations=violations), tempfile.TemporaryDirectory() as tmp:
                folder = Path(tmp)
                (folder / f'{case["id"]}-light.capture.json').write_text('{}')
                calls = [subprocess.CompletedProcess([], 0, '', '')]
                calls += [subprocess.CompletedProcess([], 0, json.dumps(ax), '') for ax in snapshots]
                calls.append(subprocess.CompletedProcess([], 0, '', ''))
                qa = Mock(side_effect=calls)
                times = [0, 0, 1] if not violations else [0, 0, 11]
                with (patch('rendered_matrix.time.monotonic', side_effect=times),
                      patch('rendered_matrix.time.sleep'),
                      patch('rendered_matrix.measure', return_value={'violations': violations}) as measure_pose):
                    result = capture_case(case, 'light', folder, qa)
                self.assertEqual([call.args[0] for call in qa.call_args_list],
                                 ['launch', *(['geometry'] * len(snapshots)), 'shot'])
                self.assertEqual(measure_pose.call_args.args[2], final)
                self.assertEqual(result['status'], 'failed' if violations else 'passed')

    def test_key_settings_capture_checks_pane_before_scrolling(self):
        case = next(case for case in manifest() if case['id'] == 'settings-accounts-720-key-bottom')
        heading = {'id': 'settings.paneTitle', 'role': 'AXHeading'}
        wrong = {'geometry': [{**heading, 'title': 'Notifications'}, {'role': 'AXHeading', 'title': 'Pace'}]}
        right = {'geometry': [{**heading, 'title': 'Accounts'}]}
        qa = Mock(return_value=subprocess.CompletedProcess([], 0, '', ''))
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / f'{case["id"]}-light.capture.json').write_text('{}')
            with (patch('rendered_matrix.time.sleep'),
                  patch('rendered_matrix.read_geometry', side_effect=[wrong, right, right]),
                  patch('rendered_matrix.measure', return_value={'violations': []})):
                result = capture_case(case, 'light', folder, qa)
        self.assertEqual(result['status'], 'passed')
        self.assertEqual([call.args[:3] for call in qa.call_args_list if call.args[0] == 'ax'],
                         [('ax', 'select-pane', 'accounts'), ('ax', 'select-pane', 'accounts'),
                          ('ax', 'scroll', 'settings.scroll')])

    def test_reset_confirmation_without_a_composited_window_retries_and_fails(self):
        case = next(case for case in manifest() if case['id'] == 'banked-resets-confirmation')
        reason = "QA reset confirmation hasn't reached the compositor"
        ready = subprocess.CompletedProcess([], 0, '', '')
        invisible = subprocess.CompletedProcess([], 1, '', reason)
        qa = Mock(side_effect=[ready, ready, invisible, invisible, invisible])
        with tempfile.TemporaryDirectory() as tmp, patch('rendered_matrix.time.sleep'):
            with self.assertRaisesRegex(RuntimeError, reason):
                capture_case(case, 'light', Path(tmp), qa)
        self.assertEqual([call.args[0] for call in qa.call_args_list], ['launch', 'ax', 'shot', 'shot', 'shot'])

    def test_shot_timeout_saves_the_pose_and_stops_the_scale(self):
        cases = [{'id': name, 'launch': ['fake'], 'window': 'settings', 'actions': []}
                 for name in ('stalled', 'later')]
        responses = [
            (0, '88', ''), (0, '{"scale":1}', ''), (0, '', ''), (0, '', ''),
            (QA_TIMED_OUT, '', 'QA shot timed out after 20s'),
            (0, '{"creations":{"1":1,"2":0}}', ''), (0, '', ''),
        ]
        with tempfile.TemporaryDirectory() as tmp, patch('rendered_matrix.command') as command:
            command.side_effect = [subprocess.CompletedProcess([], *values) for values in responses]
            result = run_scale(Path(tmp), 1, cases, ['light'])
            self.assertNotIn('down', [call.args[0][-1] for call in command.call_args_list])
            self.assertEqual(finish_live(Path(tmp), [result]), {'1': 1, '2': 0})
            saved = json.loads((Path(tmp) / '1x/result.json').read_text())
        self.assertEqual(result, saved)
        self.assertTrue(result['timedOut'])
        self.assertEqual(list(result['poses']), ['stalled-light'])
        self.assertEqual(result['reason'], 'stalled-light: QA shot timed out after 20s')
        self.assertIn('later-light', result['missing'])
        self.assertEqual(command.call_args.args[0][1:], ['display', 'down'])

    def test_vision_reads_a_stable_synthetic_label_at_each_scale(self):
        with tempfile.TemporaryDirectory() as tmp:
            for scale in (1, 2):
                path = Path(tmp) / f'{scale}x.png'
                subprocess.run(['magick', '-size', f'{240 * scale}x{48 * scale}', 'xc:white',
                                '-font', '/System/Library/Fonts/Helvetica.ttc', '-pointsize', str(20 * scale),
                                '-gravity', 'center', '-annotate', '+0+0', 'Billing period', str(path)], check=True)
                runs = [run_tool('words-fast', str(path), timeout=10) for _ in range(3)]
                self.assertEqual(runs[1:], [runs[0], runs[0]])
                self.assertEqual(normalized(' '.join(word['text'] for word in runs[0])), 'billing period')


if __name__ == '__main__':
    unittest.main()
