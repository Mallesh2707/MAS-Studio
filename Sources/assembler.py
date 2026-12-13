#!/usr/bin/env python3
"""Offline assembly and technical checks for vertical narrated videos."""
import argparse
import hashlib
import json
import math
import platform
import shutil
import subprocess as sp
import sys
import tempfile
from pathlib import Path

W, H, FPS = 1080, 1920, 24

def run(*args, capture=False):
    return sp.run([str(a) for a in args], check=True, text=True,
                  stdout=sp.PIPE if capture else None).stdout

def probe(path):
    return json.loads(run("ffprobe", "-v", "error", "-show_streams", "-show_format",
                          "-of", "json", path, capture=True))

def ff(*args):
    run("ffmpeg", "-nostdin", "-hide_banner", "-v", "error", "-filter_threads", "2",
        "-filter_complex_threads", "2", "-y", *args)

def need(file, kind):
    return next((s for s in probe(file)["streams"] if s["codec_type"]==kind), None)

def asset(base, name):
    p=(base / name).resolve()
    if not p.is_relative_to(base) or not p.is_file():
        raise ValueError(f"Missing project asset or path outside project: {name}")
    return p

def length(stream, p):
    if not stream:
        raise ValueError(f"Missing media stream: {p.name}")
    s=float(stream.get("duration") or probe(p)["format"]["duration"])
    if not math.isfinite(s) or s <= 0:
        raise ValueError(f"Invalid duration: {p.name}")
    return s

def ass_time(n):
    t=n*100//FPS
    return f"{t//360000}:{(t//6000)%60:02d}:{(t//100)%60:02d}.{t%100:02d}"

def ass_safe(s):
    if any(c in s for c in "{}\\"):
        raise ValueError("Caption may not contain braces or a backslash.")
    return s.replace("\n", r"\N")

def frame_signature(path, frame):
    # Look below the upper captions and above the lower captions. A small
    # YUV thumbnail is sensitive to a wrong shot, without requiring an exact
    # pixel hash after lossy encoding.
    t = max(0.0, frame / FPS - 0.002)
    data = sp.run(["ffmpeg", "-nostdin", "-v", "error", "-threads", "2",
                   "-ss", f"{t:.8f}", "-i", str(path), "-map", "0:v:0",
                   "-vf", "crop=trunc(iw*.86/2)*2:trunc(ih*.40/2)*2,scale=64:48:in_range=auto:out_range=tv",
                   "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "yuv420p", "-"],
                  check=True, stdout=sp.PIPE).stdout
    if len(data) != 64 * 48 * 3 // 2:
        raise ValueError(f"Missing picture at frame {frame} in {path.name}.")
    return data

def verify_picture_timing(segments, final, beats, limit=7.0):
    checks = []
    for file, beat in zip(segments, beats, strict=True):
        count = beat["beat_frames"]
        start = beat["beat_start_frame"]
        samples = sorted({min(count-1, count//4), count//2, min(count-1, count*3//4)})
        errors = []
        for i in samples:
            first = frame_signature(file, i)
            actual = frame_signature(final, start + i)
            off = sum(abs(a-b) for a,b in zip(first, actual, strict=True)) / len(first)
            errors.append(round(off, 3))
        if max(errors) > limit:
            raise ValueError(f"Scene {beat['shot']}: output picture drift or wrong footage near {start/FPS:.2f}s (pixel differences {errors}). Nothing was saved.")
        checks.append({"shot": beat["shot"], "relative_sample_frames": samples,
                       "mean_yuv_errors": errors})
    return checks

def mac_voice(text, voice, dest, rate):
    if platform.system() != "Darwin" or not voice:
        raise ValueError("For local text-to-speech, set mac_voice to an installed Hindi voice on macOS, or supply the shot's narration WAV.")
    matches=[x for x in run("say","-v","?",capture=True).splitlines()
             if "hi_IN" in x and x.split("hi_IN",1)[0].strip()==voice]
    if not matches:
        raise ValueError("The requested Hindi voice isn't installed. Use System Settings → Accessibility → Read & Speak, or supply a narration WAV.")
    run("say","-v",voice,"-r",str(rate),"-o",dest,"--",text)

def render(proj, out):
    base=proj.resolve().parent
    out=out.resolve()
    if out.suffix.lower()!=".mp4":
        raise ValueError("Output must end in .mp4.")
    if out.exists() or out.with_suffix(".review.json").exists() or out.with_suffix(".cover.jpg").exists():
        raise ValueError("Output already exists. Choose a new versioned filename.")
    out.parent.mkdir(parents=True,exist_ok=True)
    m=json.loads(proj.read_text(encoding="utf-8"))
    W,H=(1920,1080) if m.get("landscape") else (1080,1920)
    cover=asset(base,m["cover"])
    if not need(cover,"video"):
        raise ValueError("Cover needs to be an image.")
    shots=m["shots"]
    if not isinstance(shots,list) or not shots:
        raise ValueError("Add at least one scene.")
    music=asset(base,m["music"]) if m.get("music") else None
    if music and not m.get("music_rights","").strip():
        raise ValueError("Document original music or its license in music_rights.")
    show_cover=m.get("cover_frames",30) if m.get("cinematic") else 12
    if show_cover not in (4,12,30): raise ValueError("Select a supported cover duration.")
    narration = asset(base, m["narration"]) if m.get("narration") else None
    boundaries = []
    if narration:
        audio = need(narration, "audio")
        if not audio:
            raise ValueError("The narration WAV has no audio track.")
        duration = length(audio, narration)
        previous = show_cover
        for i, shot in enumerate(shots, 1):
            try:
                seconds = float(shot.get("beat_end"))
                end = round(seconds * FPS)
            except (ValueError, TypeError, OverflowError):
                raise ValueError(f"Scene {i}: enter a finite cumulative end in seconds.")
            if end <= previous or seconds > duration + 0.5 / FPS:
                raise ValueError(f"Scene {i}: end must follow the previous cut (and cover) and fit the WAV.")
            boundaries.append(end)
            previous = end
        if abs(boundaries[-1] / FPS - duration) > 0.5 / FPS + 1e-6:
            raise ValueError("The final scene end must match the WAV duration to the nearest frame.")
    scale=f"scale={W}:{H}:force_original_aspect_ratio=decrease:out_range=tv,pad={W}:{H}:(ow-iw)/2:(oh-ih)/2:color=0x160E08,setsar=1,format=yuv420p,setparams=range=limited"
    picture_format=["-c:v","libx264","-preset","fast","-threads","4",
                    "-pix_fmt","yuv420p","-color_range","tv","-video_track_timescale","24000"]
    seg=[]
    spoken=[]
    report=[]
    total=show_cover
    dialogue=[]
    seen=set()
    content_seen=set()
    header="""[Script Info]
ScriptType: v4.00+
PlayResX: 1080
PlayResY: 1920
WrapStyle: 2
ScaledBorderAndShadow: yes
[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Beat,Georgia,55,&H00F1F8FF,&H0000CCFF,&H00211611,&H00211611,-1,0,0,0,100,100,0,0,1,3,1,2,0,0,0,1
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""
    header=header.replace("PlayResX: 1080", f"PlayResX: {W}").replace("PlayResY: 1920", f"PlayResY: {H}")
    with tempfile.TemporaryDirectory(prefix="dharma-render-") as d:
        tmp=Path(d)
        covermp4=tmp/"000.mp4"
        ff("-loop","1","-framerate",FPS,"-i",cover,"-an","-vf",scale,
           "-frames:v",show_cover,*picture_format,covermp4)
        seg.append(covermp4)
        if not narration:
            opening_audio=tmp/"voice-000.wav"
            ff("-f","lavfi","-i","anullsrc=r=48000:cl=stereo",
               "-af",f"atrim=end_sample={show_cover * 2000}","-c:a","pcm_s16le",opening_audio)
            spoken.append(opening_audio)
        for i,s in enumerate(shots,1):
            video=asset(base,s["video"])
            if video in seen:
                raise ValueError(f"Shot {i}: don't reuse the same clip for multiple beats.")
            seen.add(video)
            with video.open("rb") as stream:
                source_digest=hashlib.file_digest(stream,"sha256").hexdigest()
            if source_digest in content_seen:
                raise ValueError(f"Shot {i}: duplicate footage. Use a new shot for this beat.")
            content_seen.add(source_digest)
            caption=s["caption"].strip()
            if not caption or len(caption.splitlines())>2 or any(len(l)>36 for l in caption.splitlines()):
                raise ValueError(f"Shot {i}: use one or two English caption lines up to 36 characters each.")
            video_info=need(video,"video")
            if not video_info or min(video_info["width"], video_info["height"]) <= 0:
                raise ValueError(f"Shot {i}: choose a readable video.")
            dur_video=length(video_info,video)
            if narration:
                frames = boundaries[i-1] - total
                dur_voice = frames / FPS
            else:
                if s.get("voice"):
                    voice=asset(base,s["voice"])
                else:
                    voice=tmp/f"voice-{i}.aiff"
                    mac_voice(s["hindi"],m.get("mac_voice"),voice,150 if m.get("cinematic") else 175)
                dur_voice=length(need(voice,"audio"),voice)
                frames=math.ceil(dur_voice*FPS)+4
                if not m.get("landscape") and frames/FPS>8:
                    raise ValueError(f"Shot {i}: break the narration into readable 1.8–8s beats.")
            if frames/FPS>dur_video+.025:
                raise ValueError(f"Shot {i}: narration needs {frames/FPS:.2f}s but motion is only {dur_video:.2f}s. Generate or record a better-matched beat.")
            positions={"lower":(2,.5,.79), "upper":(8,.5,.08),
                       "upper-left":(7,.09,.08), "upper-right":(9,.88,.08)}
            placement=s.get("position","upper" if m.get("cinematic") else "lower")
            if placement not in positions:
                raise ValueError(f"Shot {i}: unsupported caption position.")
            anchor,x,y=positions[placement]
            pos=r"{\an"+str(anchor)+rf"\pos({int(W*x)},{int(H*y)})"+"}"
            print(f"Rendering scene {i} of {len(shots)}", flush=True)
            phrase=ass_safe(caption)
            emphasis=s.get("emphasis")
            if emphasis and (emphasis not in caption or "\n" in emphasis):
                raise ValueError(f"Shot {i}: the highlight must match words on one caption line.")
            if emphasis:
                e=ass_safe(emphasis)
                phrase=phrase.replace(e,r"{\c&H56CFFF&}"+e+r"{\c&H00F1F8FF&}",1)
            dialogue.append(f"Dialogue: 0,{ass_time(total)},{ass_time(total+frames if narration else total+frames-1)},Beat,,0,0,0,,{pos}{phrase}")
            dest=tmp/f"{i:03}.mp4"
            ff("-i",video,"-map","0:v:0","-an","-vf",f"setpts=PTS-STARTPTS,fps={FPS},{scale}",
               "-frames:v",frames,*picture_format,dest)
            if int(need(dest,"video").get("nb_frames") or -1) != frames:
                raise ValueError(f"Shot {i}: moving picture did not fill the planned frames.")
            seg.append(dest)
            if not narration:
                voiced=tmp/f"voice-beat-{i:03}.wav"
                n=frames*2000
                ff("-i",voice,"-vn","-af",f"aresample=48000,highpass=f=75,apad=whole_len={n},atrim=end_sample={n},asetpts=N/SR/TB",
                   "-ar",48000,"-ac",2,"-c:a","pcm_s16le",voiced)
                spoken.append(voiced)
            report.append({"shot":i,"clip":s["video"],"width":video_info["width"],"height":video_info["height"],
                           "rotation":next((int(side["rotation"]) for side in video_info.get("side_data_list",[])
                                            if "rotation" in side),0),
                           "voice_seconds":round(dur_voice,3),"beat_start_frame":total,"beat_frames":frames,
                           "caption":caption,"caption_position":placement,
                           "source_sha256":source_digest})
            total+=frames
        if not m.get("landscape") and total/FPS>180:
            raise ValueError("This kit limits cuts to three minutes; check current platform upload requirements.")
        listing=tmp/"list.txt"
        listing.write_text("".join(f"file {s.name}\n" for s in seg),encoding="ascii")
        ass=tmp/"captions.ass"
        ass.write_text(header+"\n".join(dialogue)+"\n",encoding="utf-8")
        merged=tmp/"picture.mp4"
        ff("-f","concat","-safe","1","-i",listing,"-an","-c:v","copy",merged)
        if int(need(merged,"video").get("nb_frames") or -1)!=total:
            raise ValueError("The picture timeline has the wrong number of frames.")
        voice_track = narration
        if not voice_track:
            audio_list=tmp/"voices.txt"
            audio_list.write_text("".join(f"file {s.name}\n" for s in spoken),encoding="ascii")
            voice_track=tmp/"voice-timeline.wav"
            ff("-f","concat","-safe","1","-i",audio_list,"-c:a","pcm_s16le",voice_track)
        final=tmp/"review.mp4"
        common=["-vf",f"ass={ass}","-fps_mode","passthrough","-frames:v",total,
                *picture_format,"-crf","17","-c:a","aac","-ar","48000","-ac","2","-b:a","192k",
                "-movflags","+faststart","-t",total/FPS]
        norm="loudnorm=I=-16:TP=-1.5:LRA=9,aresample=48000,apad"
        inputs=["-i",merged,"-i",voice_track]
        voice_index=1
        music_index=2
        if music:
            if m.get("duck_music", True):
                mix=(f"[{voice_index}:a]asplit=2[voice][side];[{music_index}:a]aresample=48000,volume=0.16[bed];"
                     "[bed][side]sidechaincompress=threshold=0.035:ratio=5:attack=20:release=350[music];")
            else:
                mix=f"[{voice_index}:a]anull[voice];[{music_index}:a]aresample=48000,volume=0.16[music];"
            mix+=f"[voice][music]amix=inputs=2:duration=first:normalize=0,{norm}[mix]"
            ff(*inputs,"-stream_loop","-1","-i",music,"-filter_complex",mix,
               "-map","0:v:0","-map","[mix]",*common,final)
        else:
            ff(*inputs,"-map","0:v:0","-map",f"{voice_index}:a:0","-af",norm,*common,final)
        meta=probe(final)
        v=next(s for s in meta["streams"] if s["codec_type"]=="video")
        a=next(s for s in meta["streams"] if s["codec_type"]=="audio")
        if (v["width"],v["height"],v["codec_name"],a["codec_name"])!=(W,H,"h264","aac"):
            raise ValueError("Wrong output dimensions or codecs.")
        if abs(float(meta["format"]["duration"])-total/FPS)>.12:
            raise ValueError("Final duration differs from the shot plan.")
        if int(v.get("nb_frames") or -1) != total:
            raise ValueError("The export changed the planned video frame count. Nothing was saved.")
        # Full decode and matching sampled picture against every expected shot
        # detect different problems. A clean decode alone cannot prove timing.
        ff("-xerror","-i",final,"-f","null","-")
        picture_checks=verify_picture_timing(seg[1:],final,report)
        still=tmp/"cover.jpg"
        ff("-i",final,"-frames:v",1,"-q:v",2,still)
        checksum=hashlib.file_digest(final.open("rb"),"sha256").hexdigest()
        information={"status":"TECHNICAL PASS · RELEASE REVIEW REQUIRED","resolution":[W,H],
                     "fps":FPS,"sha256":checksum,"duration_s":meta["format"]["duration"],"shots":report,
                     "cover_frames":show_cover,"picture_timing_checks":picture_checks,
                     "review":["Play exact export with sound", "Check Hindi narration clarity and pronunciation",
                               "Check English timing and placement against native overlays",
                               "Check continuity, real motion, plot accuracy and music rights",
                               "Check cover crop and use native cover selection where supported"]}
        for dest, src in ((out,final),(out.with_suffix(".cover.jpg"),still)):
            # Exclusive create protects against concurrent overwrites.
            with dest.open("xb") as f, src.open("rb") as g:
                shutil.copyfileobj(g,f)
        with out.with_suffix(".review.json").open("x",encoding="utf-8") as f:
            json.dump(information,f,indent=2,ensure_ascii=False)
    print(f"Ready for human review: {out}")

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("project",type=Path)
    p.add_argument("output",type=Path)
    a=p.parse_args()
    try:
        for bin in ("ffmpeg","ffprobe"):
            if not shutil.which(bin):
                raise ValueError(f"{bin} is not on PATH. Install Homebrew ffmpeg-full on Mac.")
        render(a.project,a.output)
    except (ValueError,KeyError,TypeError,OSError,sp.CalledProcessError) as exc:
        print(f"Render stopped: {exc}",file=sys.stderr)
        return 1
    return 0

if __name__=="__main__":
    sys.exit(main())
