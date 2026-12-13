"""End-to-end offline assembly test using a generated test pattern and sine tone."""
from pathlib import Path
from tempfile import TemporaryDirectory
import subprocess as sp
import sys, json, hashlib
src = Path(__file__).resolve().parents[1]/"Sources"
if len(sys.argv)>1:
    src = Path(sys.argv[1]).resolve()

def detail(movie):
    command=[sys.executable,"-I","-B",src/"audit.py","--source-detail",movie]
    result=json.loads(sp.check_output(command))
    if len(sys.argv)>2:
        cli=json.loads(sp.check_output([sys.argv[2],"--source-detail",movie]))
        assert cli==result
    return result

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
    raw=detail(clip)
    assert raw["status"]=="no_receipt" and raw["fit_scale"]==2.8125 and raw["canvas"]==[1080,1920]
    assert raw["can_restore"] and raw["frames"]==40 and not raw["restored"]
    for name,size,count,audio,expected in [
        ("tiny","62x96",2,False,False),("wide","128x96",2,False,False),
        ("maximum","512x896",2,False,True),("oversize","514x896",2,False,False),
        ("long","64x96",242,False,False),("silent-video-with-track","64x96",2,True,False)]:
        test=d/(name+".mp4")
        tracks=["-f","lavfi","-i","anullsrc=sample_rate=48000","-shortest"] if audio else []
        ff("-f","lavfi","-i",f"color=s={size}:r=16:d={count/16}",*tracks,"-frames:v",str(count),test)
        assert detail(test)["can_restore"] is expected,name
    # Test the restoration receipt with a synthetic resized clip. No model is invoked.
    improved=d/"restored.mp4"
    ff("-i",clip,"-vf","scale=768:1344",improved)
    restored=dict(restored=True,sha256=hashlib.sha256(improved.read_bytes()).hexdigest(),
                  resolution=[768,1344],fps="16/1",cover_frames=0,
                  shots=[dict(width=384,height=672,source_sha256=raw["sha256"],
                              beat_start_frame=0,beat_frames=40)])
    improved.with_suffix(".review.json").write_text(json.dumps(restored))
    detailed=detail(improved)
    assert detailed["restored"] and detailed["source_sha256"]==raw["sha256"]
    assert detailed["shots"][0]["width"]==384 and detailed["width"]==768
    assert "384 × 672" in detailed["summary"] and not detailed["can_restore"]
    print("PASS · restoration input limits, audio exclusion, restored and original sizes")
    data=detail(target)
    assert data["status"]=="matched" and data["motion_frames"]==data["enlarged_frames"]==48
    assert data["cover_frames"]==30 and data["shots"][0]["start"]==30
    assert data["shots"][0]["width"]==384 and data["width"]==1080 and data["height"]==1920
    audit=json.loads(sp.check_output([sys.executable,"-I","-B",src/"audit.py",target]))
    assert audit["detail"]==data and all(c["passed"] for c in audit["checks"])
    if len(sys.argv)>2:
        assert data["summary"] in sp.check_output([sys.argv[2],"--audit",target],text=True)

    # Alternate EDL layout. Count timeline frames rather than media files.
    # There is no need to access or enumerate the source paths.
    edl=target.with_suffix(".edl.json")
    receipt=target.with_suffix(".review.json")
    fixture=dict(complete_length=True,sha256=info["sha256"],timeline=[0,78],fps=24,edits=[
        dict(timeline=[0,6],key="cover",native=[300,400,"25/1"]),
        dict(timeline=[6,20],key="one",native=[1080,1920,"24/1"]),
        dict(timeline=[20,67],key="two",native=[384,672,"16/1"]),
        dict(timeline=[67,78],key="cover",native=[300,400,"25/1"])])
    edl.write_text(json.dumps(fixture))
    assert detail(target)["status"]=="invalid"   # conflicting receipts
    receipt.rename(d/"old.json")
    result=detail(target)
    assert result["status"]=="matched" and result["cover_frames"]==17
    assert result["enlarged_frames"]==47 and result["motion_frames"]==61
    assert [s["start"] for s in result["shots"]]==[6,20]
    assert result["shots"][1]["fit_scale"]==2.8125
    for change,status in [({"sha256":"wrong"},"mismatch"),({"timeline":[0,75]},"invalid"),
                          ({"fps":30},"invalid"),({"fps":"16/0"},"invalid"),
                          ({"complete_length":False},"invalid")]:
        edl.write_text(json.dumps({**fixture,**change}))
        bad=detail(target)
        assert bad["status"]==status and not bad["shots"] and not bad["groups"]
    fixture["edits"][1]["timeline"][0]=7
    edl.write_text(json.dumps(fixture))
    assert detail(target)["status"]=="invalid"
    edl.write_text("{")
    assert detail(target)["status"]=="invalid"
    edl.rename(d/"bad.json")
    receipt.symlink_to(d/"old.json")
    assert detail(target)["status"]=="invalid"
    print("PASS · source resolution, shot timing, cover exclusion, stale and invalid receipts")
