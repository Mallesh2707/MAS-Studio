"""End-to-end offline assembly test using a generated test pattern and sine tone."""
from pathlib import Path
from tempfile import TemporaryDirectory
import subprocess as sp
import sys, json, hashlib
src = Path(__file__).resolve().parents[1]/"Sources"
if len(sys.argv)>1:
    src = Path(sys.argv[1]).resolve()
def ff(*args):
    sp.run(["/opt/homebrew/bin/ffmpeg","-nostdin","-v","error",*args],check=True)
with TemporaryDirectory() as td:
    d = Path(td)
    clip, voice, photo = d/"motion.mp4",d/"voice.wav",d/"poster.png"
    ff("-f","lavfi","-i","testsrc2=s=384x672:r=16:d=2.5","-pix_fmt","yuv420p",clip)
    ff("-f","lavfi","-i","sine=f=330:r=48000:d=3.25","-ac","2",voice)
    ff("-f","lavfi","-i","color=c=0x136074:s=360x640","-frames:v","1",photo)
    save=d/"story.json"
    project=dict(cover=str(photo),narrationWAV=str(voice),cinematicMythology=True,
                 music="",rights="",landscape=False,coverFrames=30,
                 scenes=[dict(video=str(clip),hindi="",beatEnd="3.25",caption="A changing pattern",captionEmphasis="changing")])
    save.write_text(json.dumps(project))
    target=d/"result.mp4"
    cmd=[sys.executable,"-I","-B",src/"worker.py","export",save,target]
    assert sp.run(cmd,capture_output=True).returncode and not target.exists()
    sp.run(cmd+["--reviewed"],check=True)
    info=json.loads(target.with_suffix(".review.json").read_text())
    assert info["cover_frames"]==30 and info["sha256"]==hashlib.sha256(target.read_bytes()).hexdigest()
    assert sp.run(cmd+["--reviewed"],capture_output=True).returncode
    meta=json.loads(sp.check_output(["/opt/homebrew/bin/ffprobe","-v","error","-show_streams","-of","json",target]))
    v,a=meta["streams"]
    assert int(v["nb_frames"])==78 and abs(float(a["duration"])-3.25)<.03 and a["channels"]==2
    print("PASS · 30 poster frames, 48 moving frames, stereo audio, checksum, overwrite protection")
