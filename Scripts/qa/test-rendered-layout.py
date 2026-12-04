#!/usr/bin/env python3
"""Regression cases for pixel evidence, scale and OCR stability."""
from itertools import combinations
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from rendered_fixtures import STATUS_TUNING, live_tuning, manifest, meter_targets
from rendered_layout import baseline, mask_distance, measure, normalized, run_tool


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
            pose = {'targets': {key: spec for key, spec in meter_targets().items() if not key.endswith('-limit')}}
            result = measure(Path('synthetic.png'), capture, {'geometry': nodes}, pose, archived=True)
            self.assertEqual([item['mode'] for item in result['text']], ['fragment', 'fragment'])
            self.assertEqual(len(result['violations']), 2)

    def test_manifest_covers_all_tuning_pairs(self):
        cases = manifest()
        self.assertIn('settings-menuBar-720-normal-top', {case['id'] for case in cases})
        pairwise = list(live_tuning())
        for i, j in combinations(range(len(STATUS_TUNING)), 2):
            self.assertEqual({(tuning[i], tuning[j]) for tuning in pairwise},
                             {(a, b) for a in STATUS_TUNING[i] for b in STATUS_TUNING[j]})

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
