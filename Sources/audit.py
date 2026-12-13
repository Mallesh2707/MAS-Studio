"""Read-only audit of a local portrait master."""
import hashlib
import json
import math
import re
import subprocess
import sys
from fractions import Fraction
from pathlib import Path


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def run(tool, *args):
    return subprocess.run(["/opt/homebrew/bin/" + tool, *args],
                          capture_output=True, text=True, check=False)


def audit(path):
    checks = []

    def record(label, passed, detail):
        checks.append({"label": label, "passed": bool(passed), "detail": detail})

    fingerprint = digest(path)
    result = run("ffprobe", "-v", "error", "-show_format", "-show_streams",
                 "-of", "json", str(path))
    if result.returncode:
        raise ValueError("Cannot read media. " + result.stderr.strip()[-400:])
    meta = json.loads(result.stdout)
    fmt = meta["format"]
    streams = meta["streams"]
    video = next((s for s in streams if s["codec_type"] == "video" and
                  not s.get("disposition", {}).get("attached_pic")), None)
    if video is None:
        raise ValueError("No playable video stream.")
    record("MP4 container", path.suffix.lower() == ".mp4" and
           "mp4" in fmt["format_name"].split(",") and
           fmt.get("tags", {}).get("major_brand", "").strip() != "qt", fmt["format_name"])
    w, h = video["width"], video["height"]
    sar = video.get("sample_aspect_ratio", "1:1")
    pixel = Fraction(sar.replace(":", "/")) if sar not in ("N/A", "0:1") else Fraction(1)
    ratio = Fraction(w, h) * pixel
    rotation = next((int(side["rotation"]) for side in video.get("side_data_list", [])
                     if "rotation" in side), 0) % 360
    if rotation in (90, 270):
        ratio = 1 / ratio
        w, h = h, w
    record("Portrait aspect", ratio == Fraction(9, 16) and rotation % 90 == 0,
           f"{ratio.numerator}:{ratio.denominator} displayed")
    record("Master resolution", w >= 1080 and h >= 1920, f"{w} × {h} oriented pixels")
    duration = float(fmt["duration"])
    record("Short duration", 0 < duration <= 180, f"{duration:.2f} s (up to 180 s)")
    rate = Fraction(video["avg_frame_rate"])
    record("Frame rate", rate > 0, f"{float(rate):.2f} fps average")
    voice = next((s for s in streams if s["codec_type"] == "audio"), None)
    record("Audio track", voice is not None, voice["codec_name"] if voice else "Missing")
    args = ["-nostdin", "-hide_banner", "-nostats", "-xerror", "-i", str(path),
            "-map", f"0:{video['index']}"]
    if voice:
        args += ["-map", f"0:{voice['index']}", "-af", "volumedetect"]
    result = run("ffmpeg", *args, "-f", "null", "-")
    record("Full picture and sound decode", result.returncode == 0,
           "Completed" if not result.returncode else result.stderr.strip()[-400:])
    peak = re.search(r"max_volume: ([-\d.]+) dB", result.stderr)
    mean = re.search(r"mean_volume: ([-\d.]+) dB", result.stderr)
    record("Audible signal", voice and result.returncode == 0 and peak and mean and
           float(peak[1]) > -60, f"Peak {peak[1]} dBFS · mean {mean[1]} dBFS"
           if peak and mean else "No verified level")
    # Inspect only the opening of the same streams used in the required checks.
    args = ["-nostdin", "-hide_banner", "-nostats", "-t", "3", "-i", str(path),
            "-map", f"0:{video['index']}", "-vf", "blackdetect=d=0.20:pic_th=0.98"]
    if voice:
        args += ["-map", f"0:{voice['index']}", "-af", "silencedetect=n=-45dB:d=0.20"]
    scan = run("ffmpeg", *args, "-f", "null", "-")
    notes = []
    if scan.returncode:
        notes.append("Opening diagnostics unavailable. Watch 0–3 s manually.")
    else:
        black = re.search(r"black_start:([\d.]+) black_end:([\d.]+)", scan.stderr)
        if black and float(black[1]) < 0.05:
            notes.append(f"Near-black opening through {float(black[2]):.2f} s. Check when the first action becomes visible.")
        else:
            notes.append("No opening near-black interval of 0.20 s detected.")
        quiet = re.search(r"silence_start: ([\d.]+)", scan.stderr)
        end = re.search(r"silence_end: ([\d.]+)", scan.stderr)
        if voice and quiet and float(quiet[1]) < 0.05 and end:
            notes.append(f"Opening audio below −45 dB through {float(end[1]):.2f} s. Listen for the first Hindi phrase.")
        elif voice:
            notes.append("No opening quiet interval of 0.20 s detected. Listen separately for voice clarity.")
    if digest(path) != fingerprint:
        raise ValueError("File changed during analysis. Run the audit again.")
    return {"checks": checks, "fingerprint": fingerprint, "opening": notes}


if __name__ == "__main__":
    try:
        print(json.dumps(audit(Path(sys.argv[1]).resolve())))
    except Exception as error:
        print(json.dumps({"error": str(error)}))
