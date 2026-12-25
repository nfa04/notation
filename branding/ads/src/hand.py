"""Pen strokes from an OFL handwriting font: shaped with its alternates, thinned to centre lines, traced, then varied like a hand.
write(text, x, y, size, seed) -> list of strokes, each [[x,y,pressure],...] in the units of the caller (y down, y = baseline)."""
import numpy as np, uharfbuzz as hb, math, functools
from PIL import Image, ImageDraw
from skimage.morphology import skeletonize
from scipy.ndimage import gaussian_filter1d, distance_transform_edt
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from fontTools.pens.basePen import BasePen
import os
SRC='/content/fonts/Caveat.ttf'; F='/content/fonts/Caveat-400.ttf'
if not os.path.exists(F):
    t=TTFont(SRC); instantiateVariableFont(t,{'wght':400},inplace=True); t.save(F)
tt=TTFont(F); gs=tt.getGlyphSet(); order=tt.getGlyphOrder(); UPM=tt['head'].unitsPerEm
face=hb.Face(hb.Blob.from_file_path(F)); hbf=hb.Font(face)
class Flat(BasePen):
    def __init__(s,g): super().__init__(g); s.c=[]
    def _moveTo(s,p): s.c.append([p])
    def _lineTo(s,p): s.c[-1].append(p)
    def _curveToOne(s,a,b,c):
        p=s.c[-1][-1]
        for i in range(1,13):
            t=i/12; u=1-t
            s.c[-1].append(tuple(u**3*p[k]+3*u*u*t*a[k]+3*u*t*t*b[k]+t**3*c[k] for k in (0,1)))
S=0.45; PAD=30
@functools.lru_cache(None)
def glyph(name):
    pen=Flat(gs); gs[name].draw(pen)
    if not pen.c: return []
    P=np.concatenate([np.array(c) for c in pen.c]); x0,y0=P.min(0); x1,y1=P.max(0)
    W,H=int((x1-x0)*S)+2*PAD,int((y1-y0)*S)+2*PAD
    acc=np.zeros((H,W),int)
    for c in pen.c:                       # non-zero winding (overlapping contours stay filled)
        a=np.array(c); area=np.sum(a[:,0]*np.roll(a[:,1],-1)-np.roll(a[:,0],-1)*a[:,1])
        im=Image.new('1',(W,H)); ImageDraw.Draw(im).polygon([((x-x0)*S+PAD,(y1-y)*S+PAD) for x,y in c],fill=1)
        acc+=np.array(im).astype(int)*(1 if area<0 else -1)
    ink=acc!=0; width=2*np.median(distance_transform_edt(ink)[skeletonize(ink)])
    sk=skeletonize(ink); pts=set(map(tuple,np.argwhere(sk)))
    def nb(p):
        r=[(p[0]+a,p[1]+b) for a,b in((0,1),(1,0),(0,-1),(-1,0))if(p[0]+a,p[1]+b) in pts]
        for a,b in((1,1),(1,-1),(-1,1),(-1,-1)):
            q=(p[0]+a,p[1]+b)
            if q in pts and (p[0]+a,p[1]) not in pts and (p[0],p[1]+b) not in pts: r.append(q)
        return r
    def edges():
        node={p for p in pts if len(nb(p))!=2}; E=[]; seen=set()
        for n in sorted(node):
            for q in nb(n):
                if (n,q) in seen: continue
                path=[n,q]; seen.add((n,q))
                while path[-1] not in node:
                    nx=[r for r in nb(path[-1]) if r!=path[-2]]
                    if not nx: break
                    path.append(nx[0])
                seen.add((path[-1],path[-2])); E.append(path)
        used={p for e in E for p in e}|node
        for p in sorted(pts-used):
            if p in used: continue
            path=[p]; used.add(p)
            while True:
                nx=[r for r in nb(path[-1]) if r not in used]
                if not nx: break
                path.append(nx[0]); used.add(nx[0])
            path.append(p); E.append(path)
        return E,node
    for _ in range(4):                    # spurs of the thinning go
        E,node=edges(); cut=False
        for e in E:
            a,b=len(nb(e[0])),len(nb(e[-1]))
            if len(e)<width*0.95 and ((a==1)!=(b==1)):
                keep=e[0] if a!=1 else e[-1]
                for p in e:
                    if p!=keep: pts.discard(p)
                cut=True; break_=True
        if not cut: break
    E,node=edges()
    # join the edges that go straight on through a crossing (crossings closer than the pen's width are one)
    E=[e for e in E if not(len(e)<width*0.55 and len(nb(e[0]))!=1 and len(nb(e[-1]))!=1)] or E
    E=[np.array(e,float) for e in E]
    def end(e,k):
        n=min(len(e)-1,max(3,int(width*1.3)))
        return (e[0],e[0]-e[n]) if k==0 else (e[-1],e[-1]-e[-1-n])
    while True:
        best=None
        for i in range(len(E)):
            for j in range(i+1,len(E)):
                for a in(0,1):
                    for b in(0,1):
                        p,d=end(E[i],a); q,f=end(E[j],b); gap=np.hypot(*(p-q))
                        if gap>width*0.95: continue
                        cos=-(d@f)/(np.hypot(*d)*np.hypot(*f)+1e-9)
                        if cos>0.55 and (best is None or cos-gap/width*.2>best[0]): best=(cos-gap/width*.2,i,j,a,b)
        if not best: break
        _,i,j,a,b=best; x=E[i] if a==1 else E[i][::-1]; y=E[j] if b==0 else E[j][::-1]
        E=[e for k,e in enumerate(E) if k not in(i,j)]+[np.concatenate([x,y])]
    out=[]
    for e in E:
        p=np.stack([(e[:,1]-PAD)/S+x0, y1-(e[:,0]-PAD)/S],1)
        if len(p)<4: p=np.array([p[0],p[0]+[6,-9]])
        else:
            closed=np.hypot(*(p[0]-p[-1]))<3/S and len(p)>width*3
            p=gaussian_filter1d(p,5.0,axis=0,mode='wrap' if closed else 'nearest')
        s,t=p[0],p[-1]                    # a hand starts at the top, or at the left when the stroke is flat
        if (t[1]-s[1])*1.0-(t[0]-s[0])*0.8>0: p=p[::-1]
        out.append(p)
    body=lambda p:-np.hypot(*np.diff(p,axis=0).T).sum()
    main=[p for p in out if -body(p)>120]; rest=[p for p in out if -body(p)<=120]
    main.sort(key=lambda p:p[:,0].min()); rest.sort(key=lambda p:p[:,0].min())
    return main+rest
def resample(p,step):
    d=np.r_[0,np.cumsum(np.hypot(*np.diff(p,axis=0).T))]
    if d[-1]<1e-6: return p
    n=max(3,int(d[-1]/step)+1); u=np.linspace(0,d[-1],n)
    return np.stack([np.interp(u,d,p[:,0]),np.interp(u,d,p[:,1])],1)
def write(text,x,y,size,seed=1,drift=0.008,messy=1.0,track=0.0,step=None):
    r=np.random.default_rng(seed); k=size/UPM; step=step or size*0.018
    b=hb.Buffer(); b.add_str(text); b.guess_segment_properties(); hb.shape(hbf,b,{'calt':True,'kern':True})
    slope=r.normal(0,drift); cx=0.0; out=[]; base=0.0
    for info,pos in zip(b.glyph_infos,b.glyph_positions):
        ch=text[info.cluster]; g=glyph(order[info.codepoint])
        base=base*0.6+r.normal(0,9*messy); sc=1+r.normal(0,.035*messy); rot=r.normal(0,.022*messy); sh=r.normal(0,.03*messy)
        ph=r.uniform(0,6.28,4); am=r.normal(0,6.5*messy,4)
        for p in g:
            q=p.copy(); X,Y=q[:,0].copy(),q[:,1].copy()
            q[:,0]=X+am[0]*np.sin(Y/170+ph[0])+am[1]*np.sin(X/140+ph[1])
            q[:,1]=Y+am[2]*np.sin(X/150+ph[2])+am[3]*np.sin(Y/190+ph[3])
            c,s=math.cos(rot),math.sin(rot); q=np.stack([q[:,0]*c-q[:,1]*s+sh*q[:,1],q[:,0]*s+q[:,1]*c],1)*sc
            ox=r.normal(0,3*messy); oy=r.normal(0,3*messy)
            q=np.stack([x+(cx+pos.x_offset+q[:,0]+ox)*k, y-(q[:,1]+pos.y_offset+base+oy)*k],1)
            q[:,1]-=(q[:,0]-x)*slope; q=resample(q,step); n=len(q)
            v=np.gradient(q,axis=0); th=np.unwrap(np.arctan2(v[:,1],v[:,0])); cur=np.abs(np.gradient(gaussian_filter1d(th,1.5) if n>5 else th))
            speed=1/(1+3.2*cur); u=np.linspace(0,1,n)
            pr=.62-.22*speed+.10*np.clip(v[:,1]/(np.hypot(*v.T)+1e-9),-1,1)+.05*np.sin(u*5+ph[0])
            pr*=np.clip(u/.10,0,1)**.5*.45+.55; pr*=1-.5*np.clip((u-.82)/.18,0,1)**1.4
            out.append([[round(float(a),3),round(float(b_),3),round(float(np.clip(c_,.12,1)),3)] for (a,b_),c_ in zip(q,pr)])
        cx+=pos.x_advance*(1+r.normal(0,.03*messy))+track*UPM+(r.normal(0,14*messy) if ch==' ' else 0)
    return out
def line(pts,seed=1,step=3,press=.5,smooth=5):
    r=np.random.default_rng(seed); p=np.array(pts,float); p=resample(p,step); p=gaussian_filter1d(p,min(smooth,max(1,len(p)/14)),axis=0,mode='nearest')
    n=len(p); p+=gaussian_filter1d(r.normal(0,1,(n,2)),8,axis=0,mode='nearest')*1.6
    u=np.linspace(0,1,n); return [[round(float(a),3),round(float(b),3),round(float(press*(.6+.4*math.sin(math.pi*min(1,.15+v)))),3)] for (a,b),v in zip(p,u)]
def draw(strokes,w,h,width=4.2,ss=3,bg='white',col=(20,20,22)):
    im=Image.new('RGB',(w*ss,h*ss),bg); d=ImageDraw.Draw(im)
    for s in strokes:
        for a,b in zip(s,s[1:]):
            n=max(1,int(math.hypot(b[0]-a[0],b[1]-a[1])*ss/1.0))
            for i in range(n+1):
                t=i/n; X=(a[0]+(b[0]-a[0])*t)*ss; Y=(a[1]+(b[1]-a[1])*t)*ss; R=(a[2]+(b[2]-a[2])*t)*width*ss/2*1.25
                d.ellipse([X-R,Y-R,X+R,Y+R],fill=col)
    return im.resize((w,h),Image.LANCZOS)
if __name__=='__main__':
    L=['Lecture 7: Photosynthesis','Light reactions happen in the thylakoid','membrane. Water is split, oxygen leaves.','2(x + 3) = 14      x + 3 = 7','x = 4    3(x - 2) = 9    x = 5','Ask about the exam on Friday!']
    st=[]
    for i,t in enumerate(L): st+=write(t,50,110+i*105,76 if i else 92,seed=i+3)
    draw(st,1300,720).save('/content/hand.png')
