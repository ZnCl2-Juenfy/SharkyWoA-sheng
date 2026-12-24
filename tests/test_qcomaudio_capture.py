"""Exercise the pinned QcomAudio driver directly, without a WDK or live mic."""
from pathlib import Path
import unittest

DRIVER = Path(__file__).resolve().parents[1] / 'drivers/QcomAudio'
if not (DRIVER / 'QcomAudio.inf').is_file():
    raise unittest.SkipTest('initialize drivers/QcomAudio first')

# The microphone fix and its packet and event tests now ship together.
from drivers.QcomAudio.tests.test_capture import CaptureTest  # noqa: E402,F401


class CapturePackageTest(unittest.TestCase):
    def test_version(self):
        self.assertIn('2.4.25.7', (DRIVER / 'QcomAudio.inf').read_text(encoding='utf-8'))
