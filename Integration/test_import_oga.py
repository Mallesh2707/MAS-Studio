"""Offline CLI tests. Inputs are synthetic and generated in memory or locally."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent


class ImportTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.directory = Path(workspace.name)
        self.input = self.directory / "sample with spaces.json"

    def invoke(self, path, status=0):
        p = subprocess.run(
            [sys.executable, "-I", "-B", str(ROOT / "import_oga.py"), str(path)],
            capture_output=True, timeout=6, cwd=self.directory,
        )
        self.assertEqual(p.returncode, status, p.stderr)
        if status:
            self.assertTrue(p.stderr)
            self.assertNotIn(b"Traceback", p.stderr)
            self.assertNotIn(str(path).encode(), p.stderr)
            self.assertEqual(p.stdout, b"")
            return p.stderr
        self.assertFalse(p.stderr)
        result = json.loads(p.stdout.decode("utf8"))
        self.assertEqual(set(result), {"source", "shots", "warnings"})
        self.assertEqual(result["source"], "Open-Generative-AI")
        self.assertTrue(result["warnings"])
        return result

    def send(self, data, status=0):
        self.input.write_text(json.dumps(data), encoding="utf8")
        return self.invoke(self.input, status)

    def test_shipped_examples(self):
        result = self.invoke(ROOT / "examples" / "video_history.json")
        self.assertEqual(len(result["shots"]), 2)
        self.assertIn("kingfisher", result["shots"][0]["prompt"])
        result = self.invoke(ROOT / "examples" / "settings.json")
        self.assertIn("bell", result["shots"][0]["prompt"])

    def test_history_order_draft_and_metadata(self):
        row = {"model": "wan2gp:wan22-t2v", "prompt": "रात",
               "id": "OMIT", "url": "https://example.invalid/OMIT"}
        state = {"selectedModel": row["model"], "prompt": "  सुबह  ",
                 "uploadedImageUrls": ["OMIT"], "extra": "OMIT",
                 "localHistory": [row, dict(row, prompt=""), row, dict(row, prompt="शाम")]}
        result = self.send(state)
        self.assertEqual([s["prompt"] for s in result["shots"]], ["शाम", "रात", "रात", "सुबह"])
        self.assertNotIn("OMIT", json.dumps(result))
        self.assertIn("Skipped 1", result["warnings"][-1])
        state["prompt"] = "रात"
        self.assertEqual(len(self.send(state)["shots"]), 3)

    def test_reference_is_ignored_even_when_unreadable(self):
        result = self.send({"model_type": "i2v_2_2", "image_start": "unavailable.png",
                            "prompt": "Leaves move.", "negative_prompt": "OMIT",
                            "seed": 812, "resolution": "480x832"})
        self.assertEqual(result["shots"], [{"title": "Shot 1", "prompt": "Leaves move."}])
        self.assertIn("image", result["warnings"][-1])
        self.assertNotIn("unavailable", json.dumps(result))
        self.assertNotIn("OMIT", json.dumps(result))
        self.assertEqual(list(self.directory.iterdir()), [self.input])

    def test_reject_unsupported_inputs(self):
        for sample in [
            [], {"prompt": "hello"}, {"model_type": "flux", "prompt": "still"},
            {"model_type": [], "prompt": "broken"}, {"localHistory": {}},
            [None], [{"model": "x", "prompt": 8}], [{"model": "x", "prompt": ""}],
            [{"model": "x", "prompt": "a"}] * 31,
            {"localHistory": [], "prompt": "x" * 3001},
            {"localHistory": [], "prompt": "x\0"}, {"localHistory": [], "prompt": "\udfff"},
        ]:
            with self.subTest(sample=str(sample)[:60]):
                self.send(sample, 2)

    def test_invalid_documents(self):
        for invalid in [
            b'{"localHistory": [],"prompt":"A","prompt":"B"}',
            b'[{"model":"x","prompt":"A","duration":NaN}]',
            b'{"localHistory": [],"prompt":"A"}' + b' ' * 1048576,
            b'[' * 1100, b'\xff', b'{',
        ]:
            self.input.write_bytes(invalid)
            self.invoke(self.input, 2)

    def test_nonfiles(self):
        self.invoke(self.input, 2)
        self.invoke(self.directory, 2)
        if os.name == "posix":
            self.input.symlink_to(ROOT / "examples" / "settings.json")
            self.invoke(self.input, 2)
            fifo = self.directory / "pipe.json"
            os.mkfifo(fifo)
            self.invoke(fifo, 2)


if __name__ == "__main__":
    unittest.main()
