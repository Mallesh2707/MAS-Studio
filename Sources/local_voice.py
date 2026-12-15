"""Generate local Hindi narration using Royal court or a stock voice."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import wave


def generate(bundle, text, output, style_id):
    if style_id == "Court":
        # The new interpreter runs in isolated mode, without our worker's sys.path.
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        from court_voice import render
        return render(bundle, text, output)
    if style_id not in ("M1","M3"): raise ValueError("Unsupported voice preset")
    import numpy as np
    import onnxruntime as ort
    ort.disable_telemetry_events()
    sys.path.insert(0, str(bundle))
    from helper import load_text_to_speech, load_voice_style

    text = " ".join(text.split())
    if not 1 <= len(text) <= 300 or not re.search("[ऄ-ह]", text):
        raise ValueError("Enter a Hindi paragraph containing Devanagari, up to 300 characters.")
    if output.suffix.lower() != ".wav" or output.exists():
        raise ValueError("Choose a new WAV filename.")
    engine = load_text_to_speech(str(bundle / "onnx"), use_gpu=False)
    style = load_voice_style([str(bundle / f"styles/{style_id}.json")])
    signal, duration = engine(text, "hi", style, total_step=8, speed=1.0)
    rate = int(engine.sample_rate)
    seconds = float(duration.item())
    if not 0.1 <= seconds <= 180:
        raise ValueError("The voice engine returned an invalid duration.")
    count = round(seconds * rate)
    samples = signal[0, :count]
    if abs(len(samples) - count) > 1 or not np.isfinite(samples).all() or np.max(np.abs(samples)) < 0.001:
        raise ValueError("The voice engine returned incomplete or silent audio.")
    with tempfile.TemporaryDirectory(dir=output.parent) as folder:
        draft = Path(folder) / "take.wav"
        with wave.open(str(draft), "wb") as wav:
            wav.setparams((1, 2, rate, 0, "NONE", "not compressed"))
            wav.writeframes((np.clip(samples, -1, 1) * 32767).astype("<i2").tobytes())
        info = json.loads(subprocess.check_output(["/opt/homebrew/bin/ffprobe", "-v", "error",
                          "-show_streams", "-of", "json", draft]))["streams"][0]
        if info["codec_name"] != "pcm_s16le" or abs(float(info["duration"]) - seconds) > 0.01:
            raise ValueError("Could not verify the generated PCM audio stream.")
        with draft.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        os.link(draft, output)
        print(f"Stock {style_id} Hindi · {seconds:.3f} s · {rate} Hz · SHA-256 {digest}")


def launch(root, text, output, style_id="Court"):
    stock = {"Court": "M3", "M1": "M1", "M3": "M3"}.get(style_id)
    if stock is None: raise ValueError("Unsupported voice preset")
    required = [".venv/bin/python", "helper.py", f"styles/{stock}.json", "MODEL-LICENSE",
                "onnx/tts.json", "onnx/unicode_indexer.json"] + [
                f"onnx/{name}.onnx" for name in ("duration_predictor", "text_encoder", "vector_estimator", "vocoder")]
    bundles = [p for p in (root / "Models").glob("VoiceAudition-Supertonic3.*")
               if all((p / name).is_file() for name in required)]
    if len(bundles) != 1:
        raise ValueError("Expected one complete installed Supertonic 3 voice bundle. Import a WAV instead.")
    bundle = bundles[0]
    os.execv(bundle / ".venv/bin/python", [str(bundle / ".venv/bin/python"), "-I", "-B", __file__, str(bundle), text, output, style_id])


if __name__ == "__main__":
    try:
        generate(Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3]), sys.argv[4])
    except Exception as exc:
        sys.exit(str(exc))
