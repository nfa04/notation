"""Pen, interface sounds and the mix. mix(name, events, dur, music, voice): writes /content/out/NAME.wav, about -14 LUFS, peaks under -1 dBTP"""
import numpy as np,soundfile as sf,subprocess,json
from scipy.signal import butter,sosfilt,fftconvolve
from scipy.ndimage import gaussian_filter1d
SR=48000
def bp(x,lo,hi): return sosfilt(butter(2,[lo,hi],'band',fs=SR,output='sos'),x)
def penbed(track,dur,fps=30,seed=1):
    """pen on glass: noise whose level and brightness follow the speed of the filmed pen. track: [(t,x,y,down)]"""
    n=int(dur*SR); r=np.random.default_rng(seed); w=r.normal(0,1,n); lowb,hib=bp(w,900,2600),bp(w,2600,7600); T=np.array([q[0] for q in track]); 
    if len(T)<3: return np.zeros(n)
    xy=np.array([[q[1],q[2]] for q in track],float); down=np.array([q[3] for q in track],float); sp=np.r_[0,np.hypot(*np.diff(xy,axis=0).T)]; sp=np.clip(sp/60,0,1.2)*down
    t=np.arange(n)/SR; e=np.interp(t,T,sp,left=0,right=0); e=gaussian_filter1d(e,SR*.007); g=1+.35*gaussian_filter1d(r.normal(0,1,n),90)*9
    y=(lowb*.55+hib*np.clip(e,0,1)*.9)*e**.8*g; 
    for i in range(1,len(T)):              # the tap of the tip as it lands
        if down[i] and not down[i-1]:
            a=int(T[i]*SR); k=np.arange(int(.03*SR)); s=np.exp(-k/(.004*SR))*np.sin(2*np.pi*(310+r.uniform(-60,60))*k/SR)*.5
            if 0<=a and a+len(k)<n: y[a:a+len(k)]+=s*r.uniform(.5,1)
    return y*.5
def tone(f,d,a=.004,dec=.12,harm=(1,.35,.12)): 
    k=np.arange(int(d*SR))/SR; return sum(h*np.sin(2*np.pi*f*(i+1)*k) for i,h in enumerate(harm))*np.exp(-k/dec)*np.clip(k/a,0,1)
def fx(kind,seed=0):
    r=np.random.default_rng(seed)
    if kind=='tick': return np.r_[tone(1174.7,.09,dec=.05),tone(1760,.5,dec=.16)]*.30
    if kind=='wrong': return (tone(233,.35,dec=.10)+tone(220,.35,dec=.10))*.24
    if kind=='key': 
        k=np.arange(int(.035*SR)); return bp(r.normal(0,1,len(k)),1200,5200)*np.exp(-k/(.0055*SR))*.5+np.sin(2*np.pi*180*k/SR)*np.exp(-k/(.008*SR))*.16
    if kind=='tap': k=np.arange(int(.05*SR)); return np.sin(2*np.pi*(420-160*k/len(k))*k/SR)*np.exp(-k/(.010*SR))*.35
    if kind=='found': return (np.pad(tone(880,.7,dec=.22),(0,4800))+np.pad(tone(1318.5,.7,dec=.25),(4800,0)))*.24
    if kind=='whoosh':
        n=int(.55*SR); w=r.normal(0,1,n); e=np.sin(np.pi*np.linspace(0,1,n)**.7)**2; return bp(w,250,1800)*e*.10
    if kind=='page': n=int(.28*SR); return bp(r.normal(0,1,n),1500,8000)*np.exp(-((np.linspace(0,1,n)-.35)/.2)**2)*.12
    if kind=='logo': return sum(np.pad(tone(f,2.2,a=.01,dec=.7,harm=(1,.2,.05)),(int(i*.07*SR),int((3-i)*.07*SR))) for i,f in enumerate((523.25,659.25,783.99,1046.5)))*.11
def room(x):
    r=np.random.default_rng(9); n=int(.9*SR); ir=np.stack([r.normal(0,1,n)*np.exp(-np.arange(n)/(.16*SR)) for _ in(0,1)],1); ir=np.stack([bp(ir[:,c],250,6000) for c in(0,1)],1); ir/=np.sqrt((ir**2).sum(0)); return np.stack([fftconvolve(x,ir[:,c])[:len(x)] for c in(0,1)],1)
def load(p):
    subprocess.run(['ffmpeg','-y','-loglevel','error','-i',p,'-ar',str(SR),'-ac','2','/tmp/l.wav'],check=True); return sf.read('/tmp/l.wav')[0]
def mix(name,dur,events=(),pen=(),music=None,start=0.,mgain=.5,fade=1.2,voice=(),penlevel=1.,duck=.30):
    n=int(dur*SR); dry=np.zeros(n)
    for i,(t,k,g) in enumerate(events):
        s=fx(k,i)*g; a=int(t*SR); m=min(len(s),n-a); 
        if a>=0 and m>0: dry[a:a+m]+=s[:m]
    v=np.zeros((n,2)); env=np.zeros(n)
    for t,p,g in voice:
        s=load(p); s=s/np.sqrt((s[np.abs(s).max(1)>.02]**2).mean())*.13*g; a=int(t*SR); m=min(len(s),n-a); v[a:a+m]+=s[:m]; env[max(0,a-int(.34*SR)):a+m]=1
    env=gaussian_filter1d(env,SR*.09)
    if len(pen): dry+=penbed(pen,dur)*penlevel*.55*(1-.72*env)
    fxs=np.stack([dry,dry],1)+room(dry)*.22
    mus=np.zeros((n,2))
    if music:
        s=load(music)[int(start*SR):]; m=min(len(s),n); mus[:m]=s[:m]; mus*=.16/max(1e-6,np.sqrt((mus[:m]**2).mean()))*mgain; mus*=(1-(1-duck)*env)[:,None]; f=int(fade*SR); mus[-f:]*=np.cos(np.linspace(0,np.pi/2,f))[:,None]
    y=mus+fxs*.62+v+room(v.mean(1))*.05; sf.write(f'/content/out/{name}_raw.wav',y/max(1,np.abs(y).max()),SR)
    p=subprocess.run(['ffmpeg','-hide_banner','-i',f'/content/out/{name}_raw.wav','-af','loudnorm=I=-14:TP=-1.5:LRA=11:print_format=json','-f','null','-'],capture_output=True,text=True).stderr; j=json.loads(p[p.rindex('{'):])
    subprocess.run(['ffmpeg','-y','-loglevel','error','-i',f'/content/out/{name}_raw.wav','-af',f"loudnorm=I=-14:TP=-1.5:LRA=11:measured_I={j['input_i']}:measured_TP={j['input_tp']}:measured_LRA={j['input_lra']}:measured_thresh={j['input_thresh']}:offset={j['target_offset']}:linear=true",'-ar',str(SR),f'/content/out/{name}.wav'],check=True)
def join(name): 
    subprocess.run(['ffmpeg','-y','-loglevel','error','-i',f'/content/out/{name}_mute.mp4','-i',f'/content/out/{name}.wav','-c:v','copy','-c:a','aac','-b:a','256k','-shortest','-movflags','+faststart',f'/content/out/{name}.mp4'],check=True)
