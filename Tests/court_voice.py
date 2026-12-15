"""Offline voice preset tests. The stock voice bundle is optional."""
import sys
from pathlib import Path
import unittest
from unittest.mock import patch
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[1]/"Sources"))
import court_voice as court
import local_voice


class TestCourt(unittest.TestCase):
    def test_pauses(self):
        self.assertGreater(court.pause_after("क्यों?"), court.pause_after("रात।"))
        self.assertEqual(court.lines_for("  आधी रात।\n\nद्वार पर व्यास थे। "), ["आधी रात।", "द्वार पर व्यास थे।"])

    def test_require_hindi_and_length(self):
        for text in ["", "no", "राजा\nnot dialogue", "क"*301]:
            with self.assertRaises(ValueError):
                court.lines_for(text)
        self.assertEqual(court.lines_for("क"*300), ["क"*300])

    def test_no_overwrite_or_wrong_format(self):
        with TemporaryDirectory() as folder:
            directory = Path(folder)
            file = directory / "my.wav"
            file.write_bytes(b"original")
            for target in (file, directory / "my.mp3"):
                with self.assertRaises(ValueError):
                    court.render(directory, "राजा", target)
            self.assertEqual(file.read_bytes(), b"original")

    def test_court_model_and_routing(self):
        with TemporaryDirectory() as folder:
            bundle = Path(folder)
            (bundle/"styles").mkdir()
            (bundle/"styles/M3.json").write_text("fake")
            with patch.object(court, "render") as render:
                local_voice.generate(bundle,"पहले\nअब", bundle/"result.wav","Court")
                render.assert_called_once_with(bundle,"पहले\nअब", bundle/"result.wav")
            with self.assertRaises(ValueError):
                local_voice.generate(bundle, "अब", bundle/"result.wav", "unknown")
            with self.assertRaises(ValueError):
                court.speaker(bundle)


if __name__=="__main__":
    unittest.main()
