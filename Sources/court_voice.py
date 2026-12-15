"""Generate Hindi narration from a local Supertonic 3 M3 model.

One line is one thought. Match pace in the duration model before inference.
The output is a clean, centered narration stem, ready to mix with music.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import wave

RATE = 48000
TARGET_WPM = 133
SEED = 94210
STYLE_SHA = "ea1ac35ccb91b0d7ecad533a2fbd0eec10c91513d8951e3b25fbba99954e159b"
TARGET = -19.5
EQ = ("highpass=f=54:p=2,equalizer=f=126:t=q:w=1.05:g=1.35,"
      "equalizer=f=202:t=q:w=1.15:g=0.7,equalizer=f=365:t=q:w=1.2:g=-1.6,"
      "equalizer=f=2780:t=q:w=1.1:g=1.95,equalizer=f=4600:t=q:w=1.4:g=0.55,"
      "acompressor=threshold=0.102:ratio=2.3:knee=2.6:attack=15:release=128:makeup=1.12")


def lines_for(text):
    lines = [" ".join(s.split()) for s in text.splitlines() if s.strip()]
    if not lines or len("\n".join(lines)) > 300 or any(
            not re.search("[ऄ-ह]", s) for s in lines):
        raise ValueError("Use Hindi on each line, up to 300 characters in total.")
    return lines


def pause_after(line):
    return 0.53 if line.endswith(("?", "？")) else 0.31


def process(signal, rate, filters=None):
    import numpy as np
    command = ["/opt/homebrew/bin/ffmpeg", "-nostdin", "-hide_banner", "-nostats",
               "-f", "f32le", "-ar", str(rate), "-ac", "1", "-i", "pipe:0"]
    if filters:
        command += ["-af", filters, "-ar", str(RATE), "-f", "f32le", "pipe:1"]
    else:
        command += ["-af", "loudnorm=I=-19.5:TP=-2:LRA=7:print_format=json",
                    "-f", "null", "-"]
    result = subprocess.run(command, input=signal.astype("<f4").tobytes(),
                            capture_output=True, check=True, timeout=90)
    if filters:
        return np.frombuffer(result.stdout, dtype="<f4").astype("float64")
    data = json.loads(re.search(rb'\{[^{}]*"input_i".*?\}', result.stderr, re.S)[0])
    return float(data["input_i"]), float(data["input_tp"])


def speaker(bundle):
    profile = bundle / "styles/M3.json"
    if hashlib.sha256(profile.read_bytes()).hexdigest() != STYLE_SHA:
        raise ValueError("Royal court requires the tested Supertonic 3 M3 stock style.")
    import onnxruntime as ort
    ort.disable_telemetry_events()
    sys.path.insert(0, str(bundle))
    import helper
    options = ort.SessionOptions()
    options.intra_op_num_threads = 2
    options.inter_op_num_threads = 1
    options.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
    onnx = str(bundle / "onnx")
    sessions = helper.load_onnx_all(onnx, options, ["CPUExecutionProvider"])
    model = helper.TextToSpeech(helper.load_cfgs(onnx), helper.load_text_processor(onnx), *sessions)
    if model.sample_rate != 44100:
        raise ValueError("Unexpected Supertonic 3 sample rate.")
    return model, helper.load_voice_style([str(profile)])


def trim(x):
    import numpy as np
    # Keep quiet consonants, tails and all internal pauses.
    power = np.mean(x[:len(x)//441*441].reshape(-1, 441)**2, axis=1)
    voiced = np.flatnonzero(power > 10**(-52/10))
    if voiced.size < 6 or not np.isfinite(x).all():
        raise ValueError("Unusable voice take. Check the text.")
    y = x[max(0, (voiced[0]-6)*441):(voiced[-1]+10)*441].copy()
    edge = np.sin(np.linspace(0, np.pi/2, 200))**2
    y[:200] *= edge
    y[-200:] *= edge[::-1]
    return y


def perform(bundle, text):
    import numpy as np
    lines = lines_for(text)
    engine, style = speaker(bundle)
    parts, log = [], []
    total = 0
    for n, line in enumerate(lines):
        spoken = line.replace("।", ".").replace("विचित्रवीर्य", "विचित्रवीर् य")
        tokens, mask = engine.text_processor([spoken], ["hi"])
        duration = float(engine.dp_ort.run(None, dict(text_ids=tokens, text_mask=mask,
                                                      style_dp=style.dp))[0].item())
        gap = pause_after(line) if n+1 < len(lines) else 0.
        words = len(line.split())
        # The duration predictor includes initial and trailing silence. Compensate
        # at the source. Never accelerate a finished WAV to meet a shot length.
        budget = words * 60 / TARGET_WPM - gap + 1.08
        speed = round(float(np.clip(duration / budget, .725, .91)), 3)
        np.random.seed(SEED+n)
        raw, length = engine._infer([spoken], ["hi"], style, 10, speed)
        size = round(length.item()*44100)
        if size <= 0 or size > raw.shape[1]:
            raise ValueError("Voice output incomplete.")
        y = trim(raw[0, :size])
        peak = float(np.max(np.abs(y)))
        rms = np.sqrt(np.mean(y**2))
        y *= min(.78/peak, .088/rms)
        start = total
        total += len(y)
        log.append(dict(line=n+1, seed=SEED+n, speed=speed, words=words,
                        start=round(start/44100, 4), end=round(total/44100, 4), pause=gap))
        parts.extend([y, np.zeros(round(gap*44100))])
        total += len(parts[-1])
    signal = np.concatenate(parts)
    y = process(signal, 44100, "aresample=48000:resampler=soxr:precision=24," + EQ)
    level, _ = process(y, RATE)
    if not np.isfinite(level):
        raise ValueError("Voice level is invalid.")
    y = process(y, RATE, f"volume={TARGET-level:.4f}dB,aresample=192000,"
                "alimiter=limit=0.762:attack=5:release=75:level=false:latency=true,aresample=48000")
    if len(y) < RATE*.1 or abs(len(y)/RATE - total/44100) > .001 or not np.isfinite(y).all():
        raise ValueError("Unexpected narration length or samples.")
    pcm = np.rint(y*32768)
    if np.max(np.abs(pcm)) >= 32767:
        raise ValueError("Narration exceeds available headroom.")
    level, peak = process(pcm/32768, RATE)
    if abs(level-TARGET) > .5 or peak > -1.95:
        raise ValueError("Check the generated voice level and peak before use.")
    return pcm.astype("<i2"), dict(beats=log, seconds=round(len(pcm)/RATE, 4),
                                  wpm=round(len(text.split())*60*RATE/len(pcm), 1),
                                  LUFS=level, dBTP=peak)


def render(bundle, text, output):
    if output.suffix.lower() != ".wav" or output.exists():
        raise ValueError("Choose a new WAV filename.")
    samples, report = perform(bundle, text)
    with tempfile.TemporaryDirectory(dir=output.parent) as folder:
        draft = Path(folder)/"take.wav"
        with wave.open(str(draft), "wb") as f:
            f.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
            f.writeframes(samples.tobytes())
        with wave.open(str(draft), "rb") as f:
            if f.getframerate() != RATE or f.readframes(len(samples)) != samples.tobytes():
                raise ValueError("Unable to verify PCM narration.")
        report["sha256"] = hashlib.sha256(draft.read_bytes()).hexdigest()
        os.link(draft, output)
    print(f"Royal court · AI Hindi M3 · {report['seconds']} s · {report['wpm']} wpm · "
          f"{report['LUFS']} LUFS · {report['dBTP']} dBTP · SHA-256 {report['sha256']}")
    return report
