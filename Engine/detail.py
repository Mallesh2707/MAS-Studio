"""Real-ESRGAN SRVGG on local Apple MLX, using only the verified numeric tensor streams."""
from pathlib import Path
import zipfile,hashlib
import argparse,fcntl,json,os,signal,subprocess as sp,sys,tempfile,time
from fractions import Fraction
sys.path.insert(0,str(Path(__file__).resolve().parent))
import render
BASE=Path.home()/'Desktop/MagicAstra/Models/Real-ESRGAN'
weights={'realesr-general-x4v3':'8dc7edb9ac80ccdc30c3a5dca6616509367f05fbc184ad95b731f05bece96292','realesr-general-wdn-x4v3':'1641f8c4464b9f097c9fdda5589273713f67cf59f3d909e0bd688f0cee269dca'}
def read_weights(name):
 import numpy as np
 p=BASE/(name+'.pth')
 if hashlib.sha256(p.read_bytes()).hexdigest()!=weights[name]: raise ValueError('Unexpected model weights')
 with zipfile.ZipFile(p) as z:
  return [np.frombuffer(z.read('archive/data/'+str(i)),dtype='<f4') for i in range(101)]
def make_model(denoise=.48):
 import numpy as np, mlx.core as mx
 main,low=map(read_weights,weights)
 mats=[denoise*w+(1-denoise)*d for w,d in zip(main,low,strict=True)]
 layers=[]
 for i in range(34):
  f=mats[i*3].reshape(48 if i==33 else 64,3 if not i else 64,3,3).transpose(0,2,3,1).copy()
  layers.append(tuple(mx.array(q,dtype=mx.float16) for q in [f,*mats[i*3+1:i*3+3]]))
 @mx.compile
 def infer(x):
  f=x.astype(mx.float16)/255
  u=f
  for w,b,a in layers[:-1]:
   u=mx.conv2d(u,w,padding=1)+b
   u=mx.where(u>=0,u,u*a)
  w,b=layers[-1]
  y=mx.conv2d(u,w,padding=1)+b
  n,h,w,c=y.shape
  y=y.reshape(n,h,w,3,4,4)+f[...,None,None]
  y=y.transpose(0,1,4,2,5,3).reshape(n,h*4,w*4,3)
  return mx.clip(y*255+0.5,0,255).astype(mx.uint8)
 def run(src):
  return np.array(infer(mx.array(src)))
 return run

def probe(path):
    args=[render.PROBE,'-v','error','-protocol_whitelist','file','-f','mov',
          '-show_streams','-of','json',str(path)]
    streams=json.loads(sp.check_output(args,timeout=20))['streams']
    if len(streams)!=1 or streams[0]['codec_type']!='video':
        raise ValueError('Use a motion-only MP4 take with no audio or additional tracks.')
    return streams[0]

def run(source,out):
    import numpy as np
    source=source.resolve(strict=True)
    if not (source.is_file() and source.suffix.lower()=='.mp4' and out.is_absolute()
            and out.suffix.lower()=='.mp4' and out.parent.is_dir()):
        raise ValueError('Choose a local MP4 and a new absolute MP4 destination.')
    receipt=out.with_suffix('.review.json')
    if any(os.path.lexists(f) for f in (out,receipt,out.with_suffix('.edl.json'))):
        raise FileExistsError('An output or its receipt already exists.')
    info=probe(source)
    w,h,n=info['width'],info['height'],int(info['nb_frames'])
    rate=Fraction(info['avg_frame_rate'])
    if not (64<=w<=512 and 96<=h<=896 and w<h and 2<=n<=241 and 1<=rate<=60 and
            Fraction(info['r_frame_rate'])==rate and info.get('sample_aspect_ratio','1:1') in ('1:1','N/A') and
            not any(side.get('rotation',0) for side in info.get('side_data_list',[]))):
        raise ValueError('Expected an upright, constant-rate 64–512 by 96–896 portrait clip with 2–241 frames.')
    digest=render.sha(source)
    sr=make_model()
    fps=str(rate)
    # Fit inside 1080 x 1920, preserving aspect ratio. Limit enlargement to 4x.
    scale=min(1080/w,1920/h,4)
    W,H=2*round(w*scale/2),2*round(h*scale/2)
    ff=['/opt/homebrew/bin/ffmpeg','-nostdin','-v','error','-xerror']
    decode=ff+['-protocol_whitelist','file','-f','mov','-i',str(source),'-frames:v',str(n+1),
               '-fps_mode','passthrough','-pix_fmt','rgb24','-f','rawvideo','-']
    frames=sp.check_output(decode,timeout=60)
    if len(frames)!=w*h*3*n:raise ValueError('Unexpected decoded picture count.')
    imgs=np.frombuffer(frames,np.uint8).reshape(n,h,w,3)
    render.power()
    with tempfile.TemporaryDirectory(prefix='.restored-',dir=out.parent) as folder:
        tmp=Path(folder)/'take.mp4'
        filters=(f'[0:v]scale={W}:{H}:flags=lanczos:out_color_matrix=bt709:out_range=tv,setsar=1,format=yuv420p[s];'
                 f'[1:v]scale={W}:{H}:flags=lanczos:out_color_matrix=bt709:out_range=tv,setsar=1,format=yuv420p,setpts=PTS-STARTPTS[o];'
                 '[s][o]blend=all_mode=normal:all_opacity=0.8:shortest=1,unsharp=5:5:0.20:3:3:0.0[final]')
        encode=ff+['-f','rawvideo','-video_size',f'{w*4}x{h*4}','-pixel_format','rgb24',
            '-framerate',fps,'-i','pipe:0','-protocol_whitelist','file','-f','mov','-i',str(source),
            '-filter_complex',filters,'-map','[final]','-an','-frames:v',str(n),'-r',fps,'-c:v','libx264',
            '-preset','fast','-crf','14','-threads','4','-pix_fmt','yuv420p','-color_range','tv',
            '-colorspace','bt709','-color_trc','bt709','-color_primaries','bt709','-movflags','+faststart',str(tmp)]
        start=time.monotonic()
        with sp.Popen(encode,stdin=sp.PIPE) as dst:
            try:
                for i,img in enumerate(imgs):
                    if i%6==0:render.power()
                    if render.cancelled:raise InterruptedError('Cancelled')
                    if time.monotonic()-start>900:raise TimeoutError('Enhancement exceeded 15 minutes.')
                    hi=sr(np.pad(img,((6,6),(6,6),(0,0)),mode='reflect')[None])[0,24:-24,24:-24]
                    dst.stdin.write(np.ascontiguousarray(hi))
                dst.stdin.close()
                if dst.wait(timeout=45):raise RuntimeError('Video encoder failed.')
            finally:
                if dst.poll() is None:dst.kill()
        v=probe(tmp)
        if (v['width'],v['height'],int(v['nb_frames']),Fraction(v['avg_frame_rate']))!=(W,H,n,rate):
            raise ValueError('Restored output failed geometry or timing verification.')
        sp.run(ff+['-i',str(tmp),'-f','null','-'],check=True,timeout=90)
        render.power()
        if render.sha(source)!=digest:raise ValueError('Source changed during processing.')
        result=dict(output=str(out),sha256=render.sha(tmp),frames=n,width=W,height=H,source_sha256=digest)
        meta=dict(sha256=result['sha256'],restored=True,model='Real-ESRGAN general x4v3',weights=weights,
                  resolution=[W,H],fps=fps,cover_frames=0,
                  shots=[dict(width=w,height=h,source_sha256=digest,beat_start_frame=0,beat_frames=n)])
        proof=tmp.with_suffix('.review.json')
        proof.write_text(json.dumps(meta,indent=2)+'\n')
        os.link(proof,receipt)
        try:os.link(tmp,out)
        except BaseException:
            if os.path.samefile(receipt,proof):receipt.unlink()
            raise
        return result

def main():
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--input',required=True,type=Path)
    cli.add_argument('--output',required=True,type=Path)
    args=cli.parse_args()
    for sig in (signal.SIGTERM,signal.SIGINT):signal.signal(sig,render.stop)
    folder=Path.home()/'Library/Application Support/MAS Studio'
    folder.mkdir(parents=True,exist_ok=True)
    with open(folder/'renderer.lock','a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        render.idle()
        print(json.dumps(run(args.input,args.output)),flush=True)

if __name__=='__main__':
    try:main()
    except BlockingIOError:sys.exit('Another render is active.')
    except Exception as exc:sys.exit(str(exc) or 'Restoration cancelled.')
