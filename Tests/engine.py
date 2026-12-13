"""Exercise both recipe builders and failure handling without a GPU or weights."""
import sys
from pathlib import Path
import unittest
from types import SimpleNamespace
from tempfile import TemporaryDirectory

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Engine"))
import render

class Check(unittest.TestCase):
    def setUp(self):
        self.tmp=TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.job=SimpleNamespace(action="render",output=Path(self.tmp.name)/"shot.mp4",
            frames=49,width=384,seed=0,model="fast",prompt="Bird takes flight.",image=None)
    def test_fast_and_standard(self):
        render.validate(self.job)
        fast=render.settings(self.job)
        self.assertIn("lcm",fast)
        self.assertIn("1.0,0.757,0.522,0.0",fast)
        self.job.model="standard"
        standard=render.settings(self.job)
        self.assertIn("10",standard)
        self.assertNotIn("lcm",standard)
    def test_input_guards(self):
        for key,bad in [("seed",-5),("frames",24),("frames",101),("image",Path("absent.jpg")),
                        ("prompt"," "),("output",Path("relative.mp4"))]:
            with self.subTest(key=key),self.assertRaises(ValueError):
                render.validate(SimpleNamespace(**{**vars(self.job),key:bad}))
    def test_full_decoder_is_separate(self):
        self.assertEqual(render.decoder_args(self.job,"preview.bin"),["--taesd","preview.bin"])
        self.job.decoder="full"
        flags=render.decoder_args(self.job,"preview.bin")
        self.assertIn("--vae-tiling",flags)
        self.assertNotIn("--taesd",flags)
        self.assertNotIn("preview.bin",flags)
    def test_existing_output(self):
        self.job.output.write_bytes(b"keep")
        with self.assertRaises(ValueError):
            render.validate(self.job)
        self.assertEqual(self.job.output.read_bytes(),b"keep")
    def test_runtime_pin(self):
        self.job.root=Path(self.tmp.name)
        binary=self.job.root/"Models/MetalRuntime/sd-cli"
        binary.parent.mkdir(parents=True)
        binary.write_text("fake")
        self.job.fast_model=None
        with self.assertRaisesRegex(ValueError,"Unexpected SHA-256"):
            render.models(self.job)
if __name__=="__main__":
    unittest.main()
