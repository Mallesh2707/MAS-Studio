"""Local single-take Wan renderer for MAS Studio. No network or model downloads."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess as sp
import sys
import tempfile
import time

SIZES = {384:672, 416:736, 448:800, 512:896}
FAST = "FastWan2.2-TI2V-5B-Q6_K.gguf"
STANDARD = "Wan2.2-TI2V-5B-Q4_K_S.gguf"
DIGESTS = {
    "sd-cli":"66b726d79a64dd13d39aa83c4cda27042dd0444fce6915f8c0981088fb463140",
    "libstable-diffusion.dylib":"baa2e44b410edde146d42659b8fe4ff4ac0ac3a4ee62392890b29cd14951ac97",
    FAST:"219b7707993aab360e4b187e2a652a67831bab396f4c6e053a0dfaf40cce172f",
    STANDARD:"ab4195ecd022e57455672771d8ec14c2589efc9ddd6b96c3578fbb326797bdbb",
    "umt5-xxl-encoder-Q4_K_M.gguf":"17cf97a5bbbc60a646d6105b832b6f657ce904a8a1ad970e4b59df0c67584a40",
    "wan2.2_vae.safetensors":"e40321bd36b9709991dae2530eb4ac303dd168276980d3e9bc4b6e2b75fed156",
    "taew2_2.safetensors":"b84609b2a133d48434bd9636bfcb44bf05168dc436e2d3cecf26256faa1f5325",
}
FF = "/opt/homebrew/bin/ffmpeg"
PROBE = "/opt/homebrew/bin/ffprobe"
cancelled = False

def stop(*_):
    global cancelled
    cancelled = True

def emit(event, message, **info):
    print(json.dumps(dict(event=event, message=message, **info)), flush=True)

def sha(path):
    with open(path, "rb") as f:
        return hashlib.file_digest(f,"sha256").hexdigest()

def require(ok, reason):
    if not ok:
        raise ValueError(reason)

def power():
    if cancelled:
        raise InterruptedError()
    line = sp.check_output(["/usr/bin/pmset","-g","batt"], text=True, timeout=6).splitlines()[0]
    require("AC Power" in line,"Connect AC power for motion generation.")

def idle():
    power()
    r = sp.run(["/usr/bin/pgrep","-x","sd-cli"], capture_output=True,timeout=6)
    require(r.returncode == 1 and not r.stderr, "Another local renderer is active." if not r.returncode else "Cannot confirm renderer status.")

def validate(x):
    if x.action == "render":
        require(x.prompt and 0 < len(x.prompt.strip()) <= 6000,"Provide a prompt up to 6,000 characters.")
        require(x.frames in range(17,98,4),"Choose 17–97 frames in steps of four.")
        require(0 <= x.seed <= 2147483647,"Choose a nonnegative 31-bit seed.")
        out=x.output
        require(out and out.is_absolute() and out.suffix==".mp4" and out.parent.is_dir(),"Choose a new absolute .mp4 in an existing folder.")
        require(not os.path.lexists(out),"The output path is already in use.")
        if x.image:
            require(x.image.is_absolute() and x.image.is_file() and x.image.suffix.lower() in (".png",".jpg",".jpeg",".webp",".bmp",".tiff",".heic"),"Select a readable local reference image.")

def decoder_args(x,tae):
    if getattr(x,"decoder","preview")=="full":
        return ["--vae-tiling","--vae-tile-size","384x384","--vae-tile-overlap","0.25"]
    return ["--taesd",tae]

def models(x):
    folder=x.root/"Models"
    runtime=folder/"MetalRuntime"
    base=folder/"Wan-5B"
    name=FAST if x.model=="fast" else STANDARD
    weights=(x.fast_model or base/FAST) if x.model=="fast" else base/STANDARD
    enc=base/"umt5-xxl-encoder-Q4_K_M.gguf"
    vae=base/"split_files/vae/wan2.2_vae.safetensors"
    tae=base/"TAE/taew2_2.safetensors"
    cli=runtime/"sd-cli"
    for path in [cli,runtime/"libstable-diffusion.dylib",enc,vae,weights]+([] if getattr(x,"decoder","preview")=="full" else [tae]):
        if cancelled: raise InterruptedError()
        label=name if path==weights else path.name
        require(path.is_file(),"Missing local file · "+label)
        require(sha(path)==DIGESTS[label],"Unexpected SHA-256 · "+label)
    for exe in (cli,FF,PROBE):
        require(os.access(exe,os.X_OK),"Missing executable · "+Path(exe).name)
    return [cli,"-M","vid_gen","--diffusion-model",weights,"--t5xxl",enc,"--vae",vae,*decoder_args(x,tae),
            "--backend","diffusion=metal,vae=metal,te=metal","--max-vram","14"]

def settings(x):
    args=["-W",str(x.width),"-H",str(SIZES[x.width]),"--video-frames",str(x.frames),"--fps","16","--seed",str(x.seed)]
    if x.model=="fast":
        return args+["--steps","3","--cfg-scale","1.0","--sampling-method","lcm","--sigmas","1.0,0.757,0.522,0.0"]
    return args+["--steps","10","--cfg-scale","4.0","--flow-shift","3.5","-n","distorted faces, deformed hands, flicker, typography"]

def generate(cmd,tmp):
    idle()
    start=time.monotonic()
    with sp.Popen(cmd,cwd=tmp,stdin=sp.DEVNULL,stdout=sp.DEVNULL,stderr=sp.DEVNULL) as job:
        try:
            while job.poll() is None:
                power()
                seconds=time.monotonic()-start
                require(seconds < 1200,"Renderer reached its twenty-minute timeout.")
                emit("progress",f"Generating on Metal · {seconds:.0f} s")
                try: job.wait(timeout=4)
                except sp.TimeoutExpired: pass
            require(job.returncode==0,f"Renderer stopped with status {job.returncode}. Check the chosen size and available memory.")
        finally:
            if job.poll() is None:
                job.terminate()
                try: job.wait(timeout=4)
                except sp.TimeoutExpired:
                    job.kill()
                    job.wait()

def ff(*args):
    return sp.check_output([FF,"-nostdin","-xerror","-v","error",*args],timeout=90,stderr=sp.PIPE)

def render(x,cmd):
    w,h=x.width,SIZES[x.width]
    out=x.output
    require(shutil.disk_usage(out.parent).free>=8*1024**3,"At least 8 GiB of free storage is needed.")
    with tempfile.TemporaryDirectory(dir=out.parent,prefix=".take-") as d:
        tmp=Path(d)
        raw=tmp/"performance.avi"
        video=tmp/"take.mp4"
        if x.image:
            frame=tmp/"keyframe.png"
            ff("-protocol_whitelist","file","-i",x.image,"-vf",f"scale={w}:{h}:force_original_aspect_ratio=increase,crop={w}:{h},setsar=1","-frames:v","1",frame)
            cmd+=["-i",frame]
        generate(cmd+["-p",x.prompt,"-o",raw],tmp)
        power()
        emit("progress","Verifying the entire video…",progress=.94)
        # The AVI comment can contain absolute paths, prompts and the renderer graph.
        ff("-i",raw,"-map","0:v:0","-map_metadata","-1","-map_chapters","-1",
           "-metadata","comment=AI-generated video · MAS Studio · "+("FastWan 2.2" if x.model=="fast" else "Wan 2.2"),
           "-an","-c:v","libx264","-crf","15","-preset","fast","-pix_fmt","yuv420p","-movflags","+faststart",video)
        v=json.loads(sp.check_output([PROBE,"-v","error","-show_streams","-of","json",video],timeout=30))["streams"][0]
        require((v["width"],v["height"],v["r_frame_rate"],int(v["nb_frames"]))==(w,h,"16/1",x.frames),"Unexpected dimensions or duration.")
        pixels=ff("-i",video,"-vf","scale=72:128:flags=area,format=gray","-f","rawvideo","pipe:1")
        n=72*128
        frames=[pixels[i:i+n] for i in range(0,len(pixels),n)]
        require(len(pixels)==x.frames*n and min(map(sum,frames))>4*n and len(set(frames))>=.8*x.frames,"Output failed the moving-frame check.")
        digest=sha(video)
        power()
        os.link(video,out)
        emit("complete","Verified local MP4",output=str(out),sha256=digest,progress=1)

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("action",choices=("render","preflight"))
    p.add_argument("--root",type=Path,default=Path.home()/"Desktop/MagicAstra")
    p.add_argument("--model",choices=("fast","standard"),default="fast")
    p.add_argument("--fast-model",type=Path)
    p.add_argument("--prompt")
    p.add_argument("--image",type=Path)
    p.add_argument("--output",type=Path)
    p.add_argument("--decoder",choices=("preview","full"),default="preview")
    p.add_argument("--width",type=int,choices=SIZES,default=384)
    p.add_argument("--frames",type=int,default=49)
    p.add_argument("--seed",type=int,default=1024)
    p.add_argument("--dry-run",action="store_true")
    x=p.parse_args()
    validate(x)
    x.root=x.root.resolve()
    if x.fast_model: x.fast_model=x.fast_model.resolve()
    os.environ.update(PATH="/opt/homebrew/bin:/usr/bin:/bin",HF_HUB_OFFLINE="1",TRANSFORMERS_OFFLINE="1")
    folder=Path.home()/"Library/Application Support/MAS Studio"
    folder.mkdir(parents=True,exist_ok=True)
    with open(folder/"renderer.lock","a") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        idle()
        cmd=models(x)+settings(x)
        idle()
        if x.action=="preflight" or x.dry_run:
            emit("ready","Runtime and model hashes verified.",progress=1)
        else:
            with sp.Popen(["/usr/bin/caffeinate","-i","-w",str(os.getpid())]) as keep:
                try: render(x,cmd)
                finally:
                    if keep.poll() is None: keep.terminate()

if __name__=="__main__":
    signal.signal(signal.SIGTERM,stop)
    signal.signal(signal.SIGINT,stop)
    try: main()
    except InterruptedError:
        emit("error","Cancelled.")
        sys.exit(130)
    except BlockingIOError:
        emit("error","MAS Studio is busy.")
        sys.exit(1)
    except Exception as exc:
        emit("error",str(exc)[:350])
        sys.exit(1)
