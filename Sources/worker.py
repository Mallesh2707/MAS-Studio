"""Local subprocess boundary for the SwiftUI editor."""
import json, os, shutil, subprocess, sys, tempfile, time
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
from assembler import render, ff, probe

ROOT = Path.home() / "Desktop/MagicAstra"
# Foundation may already launch the child as its process-group leader.
if os.getpgrp() != os.getpid():
    os.setsid()
os.environ.update(PATH="/opt/homebrew/bin:/usr/bin:/bin", HF_HUB_OFFLINE="1",
                  TRANSFORMERS_OFFLINE="1", PYTHONUNBUFFERED="1")
def assemble(project, output, review=None):
    p=json.loads(Path(project).read_text())
    cinematic = p.get("cinematicMythology") is True
    if cinematic and review != "--reviewed":
        raise ValueError("Review the cinematic sequence before exporting.")
    with tempfile.TemporaryDirectory(prefix="dharma-assets-") as tmp:
        folder=Path(tmp)
        staged={}
        def stage(path):
            if not path: return None
            src=Path(path).resolve(strict=True)
            if src not in staged:
                dst=folder/f"{len(staged)}{src.suffix}"
                try: os.link(src,dst)
                except OSError: shutil.copyfile(src,dst)
                staged[src]=dst.name
            return staged[src]
        if not p["scenes"]: raise ValueError("Add a scene before exporting.")
        narration = stage(p.get("narrationWAV")) if cinematic else None
        if cinematic and (not narration or Path(narration).suffix.lower() != ".wav"):
            raise ValueError("Choose one continuous narration WAV for Cinematic Mythology.")
        shots=[]
        for i,s in enumerate(p["scenes"],1):
            if not s["video"]: raise ValueError(f"Scene {i} needs generated or imported footage.")
            shots.append(dict(video=stage(s["video"]),beat_end=s.get("beatEnd"),
                              voice=None if cinematic else stage(s["voice"]),
                              hindi=s["hindi"],caption=s["caption"],
                              position=s.get("captionPosition") or ("upper" if cinematic else "lower"),
                              emphasis=(s.get("captionEmphasis") or "").strip()))
            if not cinematic and not s["voice"] and not s["hindi"].strip(): raise ValueError(f"Add Hindi narration to scene {i}.")
        cover=stage(p["cover"] or p["scenes"][0]["image"])
        if not cover:
            ff("-i",folder/shots[0]["video"],"-frames:v",1,folder/"cover.jpg")
            cover="cover.jpg"
        manifest=folder/"manifest.json"
        manifest.write_text(json.dumps(dict(cover=cover,cover_frames=p.get("coverFrames",30),music=stage(p["music"]),music_rights=p["rights"],
            mac_voice="Lekha",landscape=p["landscape"],narration=narration,cinematic=cinematic,duck_music=cinematic or p.get("duckMusic",True),shots=shots)))
        render(manifest,Path(output))

if __name__=="__main__":
    try:
        if sys.argv[1]=="export": assemble(*sys.argv[2:])
        elif sys.argv[1] == "voice":
            from local_voice import launch
            launch(ROOT, *sys.argv[2:])
        else: raise ValueError("Unknown worker task.")
    except Exception as exc:
        sys.exit(str(exc))
