"""Read-only audit of a local portrait master."""
import hashlib
import json
import math
import re
import subprocess
import sys
from fractions import Fraction
from pathlib import Path
from stat import S_ISREG


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def run(tool, *args):
    return subprocess.run(["/opt/homebrew/bin/" + tool, *args],
                          capture_output=True, text=True, check=False)


def dimensions(video):
    w,h = video["width"],video["height"]
    rotation = next((int(side["rotation"]) for side in video.get("side_data_list", [])
                     if "rotation" in side), 0) % 360
    return (h,w) if rotation in (90,270) else (w,h)


def source_detail(path, video, fingerprint, stream_count, landscape=False):
    """Read a sibling receipt only. Source paths in it are never opened."""
    w,h = dimensions(video)
    rate = Fraction(video["avg_frame_rate"])
    if rate <= 0 or min(w,h) <= 0:
        raise ValueError("No usable picture dimensions or frame rate.")
    tw,th = (1920,1080) if landscape else (1080,1920)
    scale = min(tw/w, th/h)
    frame_count = int(video["nb_frames"]) if str(video.get("nb_frames","")).isdigit() else 0
    eligible = (path.suffix.lower()==".mp4" and stream_count==1 and
                64<=w<=512 and 96<=h<=896 and w<h and
                1<=rate<=60 and Fraction(video["r_frame_rate"])==rate and
                video.get("sample_aspect_ratio","1:1") in ("1:1","N/A") and
                not any(s.get("rotation") for s in video.get("side_data_list",[])) and
                2<=frame_count<=241)
    result = dict(status="no_receipt", sha256=fingerprint, width=w, height=h,
                  frames=frame_count, restored=False, can_restore=eligible,
                  fps=float(rate), output=f"File · {w} × {h} · {float(rate):g} fps",
                  summary="Earlier source sizes are unknown.",
                  advice="Review facial detail at full size. Scaling and frame interpolation cannot establish original detail.",
                  groups=[], shots=[])
    # These comparisons describe the recorded rasters, before any artistic crops.
    receipts = [p for p in (path.with_suffix(".edl.json"),path.with_suffix(".review.json"))
                if p.is_symlink() or p.exists()]
    if not receipts:
        result.update(canvas=[tw,th], fit_scale=round(scale,4),
                      summary=f"No source receipt. Fit on a {tw} × {th} canvas · {scale:.2f}×.")
        result["advice"] = ("Earlier input size is unknown. " +
            ("Enlarging this file may soften faces. Use a higher-resolution take when possible."
             if scale>1 else "Inspect the original take at full size before accepting it."))
        return result
    try:
        if len(receipts)!=1:
            raise ValueError
        receipt=receipts[0]
        attrs=receipt.lstat()
        if not S_ISREG(attrs.st_mode) or attrs.st_size>8_000_000:
            raise ValueError
        data=json.loads(receipt.read_bytes())
        if data["sha256"] != fingerprint:
            result.update(status="mismatch",summary="Receipt SHA-256 differs. Earlier source sizes are unknown.",
                          advice="Choose the receipt made with this exact export.")
            return result
        frames=frame_count
        if frames<1 or Fraction(str(data["fps"]))!=rate:
            raise ValueError
        is_edl = receipt.name.endswith(".edl.json")
        if is_edl:
            if data.get("complete_length") is not True or data["timeline"] != [0,frames]:
                raise ValueError
            edits=data["edits"]
            cursor=cover=0
        else:
            if data["resolution"]!=[w,h]:
                raise ValueError
            edits=data["shots"]
            cursor=cover=data["cover_frames"]
            if type(cover) is not int or not 0<=cover<frames:
                raise ValueError
        shots,groups=[],{}
        enlarged=0
        for item in edits:
            if is_edl:
                first,last=item["timeline"]
                image=item["key"]=="cover"
                sw,sh=item["native"][:2]
            else:
                first=item["beat_start_frame"]
                if type(item["beat_frames"]) is not int:
                    raise ValueError
                last=first+item["beat_frames"]
                image=False
                sw,sh=item["width"],item["height"]
                if item.get("rotation",0) % 360 in (90,270):
                    sw,sh=sh,sw
            if (any(type(x) is not int for x in (first,last,sw,sh)) or
                first!=cursor or not first<last<=frames or not 0<min(sw,sh)<=max(sw,sh)<=131072):
                raise ValueError
            cursor=last
            count=last-first
            if image:
                cover+=count
                continue
            fit=min(w/sw,h/sh)
            if fit>1:
                enlarged+=count
            groups[(sw,sh)]=groups.get((sw,sh),0)+count
            shots.append(dict(start=first,end=last,width=sw,height=sh,fit_scale=round(fit,4),
                              label=f"{first/float(rate):.2f}–{last/float(rate):.2f} s  ·  {sw} × {sh}  ·  {fit:.2f}× fit"))
        if cursor!=frames or not shots:
            raise ValueError
        motion=frames-cover
        labels=[f"{sw} × {sh}  ·  {count:,} frames  ·  {count/motion:.1%} of motion"
                for (sw,sh),count in sorted(groups.items(),key=lambda kv:-kv[1])]
        restored_take=not is_edl and data.get("restored") is True
        if restored_take:
            if (len(shots)!=1 or cover!=0 or
                    not re.fullmatch("[a-f0-9]{64}",edits[0].get("source_sha256",""))):
                raise ValueError
        result.update(status="matched",motion_frames=motion,cover_frames=cover,
                      enlarged_frames=enlarged,groups=labels,shots=shots,
                      summary=f"{enlarged:,} of {motion:,} motion frames ({enlarged/motion:.1%}) use smaller sources. "
                              f"Excluded {cover:,} cover frames.",
                      advice="Export SHA-256 matches. Input sizes come from the receipt. Fit assumes the full frame. "
                             "Cropping can increase enlargement. Inspect faces at actual size before release.")
        if restored_take:
            original=shots[0]
            result.update(restored=True,can_restore=False,source_sha256=edits[0]["source_sha256"],
                          summary=f"Restored from {original['width']} × {original['height']} to {w} × {h}.",
                          advice="Export SHA-256 matches. Restoration estimates fine detail. Compare faces and movement with the original before assigning this take.")
    except (ValueError, TypeError, KeyError, ArithmeticError, OSError, RecursionError):
        result.update(status="invalid",summary="Source sizes unavailable. The receipt or timeline is invalid.",
                      advice="Keep one matching, complete edit list or review receipt beside this file.")
    return result


def inspect_detail(path, landscape=False):
    if path.suffix.lower() not in (".mp4",".m4v",".mov") or not path.is_file():
        raise ValueError("Choose a local MP4, M4V or MOV file.")
    fingerprint=digest(path)
    result=run("ffprobe","-v","error","-protocol_whitelist","file","-f","mov",
               "-show_streams","-of","json",str(path))
    streams=json.loads(result.stdout).get("streams",[]) if not result.returncode else []
    video=next((s for s in streams if s["codec_type"]=="video" and
                not s.get("disposition",{}).get("attached_pic")),None)
    if not video:
        raise ValueError("No playable video stream.")
    detail=source_detail(path,video,fingerprint,len(streams),landscape)
    if digest(path)!=fingerprint:
        raise ValueError("File changed during inspection.")
    return detail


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
    record("Output resolution", w >= 1080 and h >= 1920, f"{w} × {h} oriented pixels")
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
    return {"checks": checks, "fingerprint": fingerprint, "opening": notes,
            "detail":source_detail(path,video,fingerprint,len(streams))}


if __name__ == "__main__":
    try:
        if sys.argv[1] in ("--source-detail","--source-detail-landscape"):
            report=inspect_detail(Path(sys.argv[2]).resolve(),sys.argv[1].endswith("-landscape"))
        else:
            report=audit(Path(sys.argv[1]).resolve())
        print(json.dumps(report,ensure_ascii=False))
    except Exception as error:
        print(json.dumps({"error": str(error)}))
        sys.exit(1)
