import unittest

import numpy as np

from verify_audio_route import RATE, verify


class AudioRouteVerificationTests(unittest.TestCase):
    def test_full_signal_matches_despite_recording_lead_in_and_gain(self):
        source = np.random.default_rng(12).normal(0, 0.15, RATE * 3)
        capture = np.pad(source * 0.3, (RATE, RATE))
        self.assertEqual(verify(source, capture), (1, 30))

    def test_silent_or_truncated_signal_is_rejected(self):
        source = np.random.default_rng(12).normal(0, 0.15, RATE * 3)
        for start, end in [(0, RATE * 3), (0, RATE // 2),
                           (RATE, RATE * 2), (RATE * 2, RATE * 3)]:
            capture = np.pad(source, (RATE, RATE))
            capture[RATE + start:RATE + end] = 0
            with self.subTest(start=start, end=end), self.assertRaises(ValueError):
                verify(source, capture)
