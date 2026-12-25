"""Small deterministic edit engine: skia frames -> ffmpeg, filmed clips as layers, pen sprite on the recorded pen track, sound events."""
import skia,numpy as np,subprocess,json,math,os,functools
A='/content/notation/assets/fonts/'; C='/content/clips/'
INK=0xFF17181A; MUTE=0xFF8A8D92; HAIR=0xFFE3E3E0; PAPER=0xFFFBFAF7; WHITE=0xFFFFFFFF; AMBER=0xFFFFC21F; BLUE=0xFF4285F4; RED=0xFFF44336; GREEN=0xFF4CAF50
@functools.lru_cache(None)
def face(w): return skia.Typeface.MakeFromFile(A+f'Inter-{w}.ttf')
@functools.lru_cache(None)
def font(w,s): f=skia.Font(face(w),s); f.setSubpixel(True); f.setEdging(skia.Font.Edging.kAntiAlias); f.setHinting(skia.FontHinting.kNone); return f
def cl(x,a=0.,b=1.): return max(a,min(b,x))
def seg(t,a,b): return cl((t-a)/(b-a)) if b>a else float(t>=a)
def io(x): return x*x*x*(x*(6*x-15)+10)
def out(x): return 1-(1-x)**4
def lerp(a,b,t): return a+(b-a)*t
def col(c,a=1.): return skia.Color((c>>16)&255,(c>>8)&255,c&255,int(((c>>24)&255)*cl(a)))
def P(c,a=1.,**k): return skia.Paint(Color=col(c,a),AntiAlias=True,**k)
def width(s,w,sz,tr=0.): 
    f=font(w,sz); return f.measureText(s)+tr*sz*max(0,len(s)-1)
KERN={}
def glyphs(s,w,sz,tr):
    f=font(w,sz); x=0; r=[]
    for i,ch in enumerate(s):
        r.append((ch,x)); pair=s[i:i+2]; k=(w,pair)
        if k not in KERN: KERN[k]=(font(w,200).measureText(pair)-(font(w,200).measureText(pair[1]) if len(pair)>1 else 0))/200
        x+=KERN[k]*sz+tr*sz
    return r,x-tr*sz
def text(c,s,x,y,sz,w='Light',color=INK,a=1.,align='l',tr=None):
    tr=(-.022 if sz>60 else -.008) if tr is None else tr; g,W=glyphs(s,w,sz,tr); x-= W/2 if align=='c' else W if align=='r' else 0
    f=font(w,sz); p=P(color,a)
    for ch,dx in g:
        if ch!=' ': c.drawString(ch,x+dx,y,f,p)
    return W
def rise(c,lines,x,y,sz,t,t0,t1=1e9,w='Light',color=INK,align='l',lead=1.14,stag=.09,dur=.75,colors=None):
    """lines come up from behind their own baseline, one after the other; at t1 they fade"""
    for i,s in enumerate(lines):
        k=out(seg(t,t0+i*stag,t0+i*stag+dur)); o=1-io(seg(t,t1,t1+.35))
        if k<=0 or o<=0: continue
        yy=y+i*sz*lead; c.save(); c.clipRect(skia.Rect.MakeLTRB(-1e4,yy-sz*1.02,1e4,yy+sz*.30)); text(c,s,x,yy+(1-k)*sz*1.15,sz,w,(colors or {}).get(i,color),o,align); c.restore()
class Footage:
    def __init__(s,name):
        s.m=json.load(open(C+name+'.json')); s.w,s.h=int(s.m['w']),int(s.m['h']); s.dpr=s.m['dpr']; f=f'/content/raw/{name}.rgba'; os.makedirs('/content/raw',exist_ok=True)
        if not os.path.exists(f) or os.path.getmtime(f)<os.path.getmtime(C+name+'.mp4'): subprocess.run(['ffmpeg','-y','-loglevel','error','-i',C+name+'.mp4','-f','rawvideo','-pix_fmt','rgba',f+'.p'],check=True); os.replace(f+'.p',f)
        s.a=np.memmap(f,np.uint8,'r').reshape(-1,s.h,s.w,4); s.n=len(s.a); s.track=s.m['track']
    def img(s,i): return skia.Image.fromarray(np.ascontiguousarray(s.a[max(0,min(s.n-1,int(i)))]),colorType=skia.kRGBA_8888_ColorType)
    def pen(s,i):
        r=s.track[max(0,min(s.n-1,int(i)))]; return (r[0]*s.dpr,r[1]*s.dpr,r[2]) if r[0] is not None else None
SM=skia.SamplingOptions(skia.CubicResampler.Mitchell())
def shadow(c,r,rad,a=.16,blur=46,dy=26):
    c.drawRRect(skia.RRect.MakeRectXY(r.makeOffset(0,dy),rad,rad),skia.Paint(Color=col(0xFF1A1610,a),AntiAlias=True,MaskFilter=skia.MaskFilter.MakeBlur(skia.kNormal_BlurStyle,blur)))
def panel(c,im,dst,src=None,rad=26,a=1.,sh=.16):
    """a piece of the filmed screen on the page, hairline and soft shadow"""
    if sh: shadow(c,dst,rad,sh*a)
    c.save(); c.clipRRect(skia.RRect.MakeRectXY(dst,rad,rad),True); c.drawImageRect(im,src or skia.Rect.MakeWH(im.width(),im.height()),dst,SM,P(WHITE,a)); c.restore()
    c.drawRRect(skia.RRect.MakeRectXY(dst,rad,rad),P(0xFFD9D8D4,a,Style=skia.Paint.kStroke_Style,StrokeWidth=1.5))
_pen=None
def penart(c,x,y,scale=1.,lift=0.,a=1.):
    global _pen
    if _pen is None:
        import numpy as _n; from PIL import Image as _I
        s_=_n.asarray(_I.open('/content/pen.png').convert('RGBA')).astype(float); h_,w_=s_.shape[:2]; yy,xx=_n.mgrid[0:h_,0:w_]; al=s_[...,3]; f=_n.clip(_n.minimum(_n.minimum(xx/260.,(h_-1-yy)/180.),_n.minimum((w_-1-xx)/160.,yy/160.)),0,1); f=f*f*(3-2*f); sh=al<200
        al=_n.where(sh,_n.clip(al-9,0,255)*255/246*f*.8,al); s_[...,3]=al; _pen=skia.Image.fromarray(s_.astype(_n.uint8).copy(order='C'),colorType=skia.kRGBA_8888_ColorType)
    TIP=(200,1200); c.save(); c.translate(x+lift*18,y-lift*26); c.scale(scale,scale); c.drawImage(_pen,-TIP[0],-TIP[1],SM,P(WHITE,a)); c.restore()
def touch(c,x,y,k):
    if 0<k<1: 
        r=26+34*out(k); c.drawCircle(x,y,r,P(INK,.16*(1-k))); c.drawCircle(x,y,22,P(INK,.22*(1-k)))
def mark(c,cx,cy,size,t,ink=INK,pen=True,tile=False,events=None):
    """the logo writing itself: t 0..1 = the stem and the diagonal, then the pen settles as the right stem"""
    k=size/1024; c.save(); c.translate(cx,cy); c.scale(k,k)
    if tile:
        a=io(seg(t,.70,.88)); 
        if a>0:
            pa=skia.Paint(AntiAlias=True,Shader=skia.GradientShader.MakeLinear([skia.Point(0,-512),skia.Point(0,512)],[0xFF5B9BFF,0xFF2F6FE0])); pa.setAlphaf(a); s=lerp(.92,1,a); c.save(); c.scale(s,s); c.drawRRect(skia.RRect.MakeRectXY(skia.Rect.MakeLTRB(-512,-512,512,512),230,230),pa); c.restore()
        inkc=[lerp(((ink>>s_)&255),255,io(seg(t,.70,.80))) for s_ in(16,8,0)]; ink=0xFF000000|int(inkc[0])<<16|int(inkc[1])<<8|int(inkc[2]); c.scale(1.12,1.12)
    c.translate(-495,-500); a1,a2=io(seg(t,.04,.30)),io(seg(t,.30,.62)); p=skia.Path(); p.moveTo(300,760)
    tip=(300,760)
    if a1>0: tip=(300,lerp(760,280,a1)); p.lineTo(*tip)
    if a2>0: tip=(lerp(300,690,a2),lerp(280,590,a2)); p.lineTo(*tip)
    if a1>0: c.drawPath(p,skia.Paint(Color=ink,AntiAlias=True,Style=skia.Paint.kStroke_Style,StrokeWidth=100,StrokeCap=skia.Paint.kRound_Cap,StrokeJoin=skia.Paint.kRound_Join))
    if pen:
        s=out(seg(t,.62,.80)); px,py=(tip[0],tip[1]-210) if s==0 else (lerp(690,690,s),lerp(380,600,s)); rot=lerp(28,0,s)
        o=cl(t/.05); c.save(); c.translate(px,py+210 if s==0 else lerp(590,810,s)); c.rotate(rot); c.translate(-690,-810)
        body=skia.Path(); body.moveTo(640,240); body.arcTo(50,50,0,skia.Path.ArcSize.kSmall_ArcSize,skia.PathDirection.kCW,740,240); body.lineTo(740,600); body.lineTo(690,810); body.lineTo(640,600); body.close(); c.drawPath(body,P(ink,o)); c.drawRect(skia.Rect.MakeLTRB(640,300,740,340),P(0xFFC7D9FB,o))
        am=skia.Path(); am.moveTo(640,600); am.lineTo(690,810); am.lineTo(740,600); am.quadTo(690,625,640,600); am.close(); c.drawPath(am,P(0xFFFFC21F if not tile else 0xFFFFD54A,o)); c.restore()
    c.restore()
def endcard(c,W,H,t,line='Write by hand. Find it, check it, keep it.',dark=False):
    """last 2.6 s of every film"""
    bg,fg,mu=(0xFF121316,0xFFF3F2EE,0xFF9A9CA2) if dark else (PAPER,INK,MUTE); a=io(seg(t,0,.25)); c.drawRect(skia.Rect.MakeWH(W,H),P(bg,a))
    if a<1: return
    v=H>W; s=min(W,H); y=H*(.30 if v else .37); mark(c,W/2,y,s*(.24 if v else .25),seg(t,.2,1.45),ink=fg,tile=True)
    z=s*(.092 if v else .085); rise(c,['Notation'],W/2,y+s*(.27 if v else .245),z,t,1.15,color=fg,align='c'); z2=s*(.036 if v else .031)
    rise(c,[line],W/2,y+s*(.335 if v else .30),z2,t,1.35,w='Regular',color=mu,align='c')
    o=io(seg(t,1.6,2.0)); text(c,'Free and open source',W/2,H*(.575 if v else .845),z2*.92,'Regular',mu,o,'c'); text(c,'notation.noelaeby.me',W/2,H*(.575 if v else .845)+z2*1.6,z2*1.12,'Medium',fg,o,'c')
def render(name,W,H,dur,draw,fps=30,bg=PAPER,jobs=int(os.environ.get('JOBS','8')),only=None,ss=1):
    """draw(canvas,t) for every frame, in parallel pieces; only=[t,...]: stills to look at"""
    import multiprocessing as mp
    os.makedirs('/content/out',exist_ok=True); n=round(dur*fps)
    def one(i,surf=None):
        s=skia.Surface(W,H); c=s.getCanvas(); c.clear(bg); draw(c,i/fps); return s
    if only is not None:
        from PIL import Image
        ims=[Image.fromarray(one(round(t*fps)).makeImageSnapshot().toarray(colorType=skia.kRGBA_8888_ColorType)[:,:,:3]) for t in only]; k=.42 if H>W else .5; w,h=int(W*k),int(H*k); cols=5 if H>W else 3; R=-(-len(ims)//cols)
        sh=Image.new('RGB',(cols*(w+8),R*(h+8)),(120,120,120)); [sh.paste(im.resize((w,h),Image.LANCZOS),((j%cols)*(w+8),(j//cols)*(h+8))) for j,im in enumerate(ims)]; sh.save(f'/content/out/{name}_sheet.jpg',quality=88); return
    def part(j):
        a,b=n*j//jobs,n*(j+1)//jobs; ff=subprocess.Popen(['ffmpeg','-y','-loglevel','error','-f','rawvideo','-pix_fmt','rgba','-s',f'{W}x{H}','-r',str(fps),'-i','-','-c:v','libx264','-preset','medium','-crf','14','-pix_fmt','yuv420p','-colorspace','bt709','-color_primaries','bt709','-color_trc','bt709','-vf','scale=out_color_matrix=bt709:out_range=tv',f'/content/out/{name}_{j}.mp4'],stdin=subprocess.PIPE)
        for i in range(a,b): ff.stdin.write(one(i).makeImageSnapshot().tobytes() if False else one(i).makeImageSnapshot().toarray(colorType=skia.kRGBA_8888_ColorType).tobytes())
        ff.stdin.close(); ff.wait()
    ps=[mp.get_context('fork').Process(target=part,args=(j,)) for j in range(jobs)]; [p.start() for p in ps]; [p.join() for p in ps]; assert all(p.exitcode==0 for p in ps)
    open(f'/content/out/{name}.txt','w').write(''.join(f"file '{name}_{j}.mp4'\n" for j in range(jobs))); subprocess.run(['ffmpeg','-y','-loglevel','error','-f','concat','-safe','0','-i',f'/content/out/{name}.txt','-c','copy',f'/content/out/{name}_mute.mp4'],check=True); print(name,'rendered',n)
class Seq:
    """clips one after the other: [(name, speed, extra hold in s, label)]; frame(t), pen(t) and when each label starts"""
    def __init__(s,items,t0=0.):
        s.r=[]; s.at={}; t=t0
        for name,sp,hold,*lab in items:
            f=Footage(name); d=f.n/30/sp+hold; s.r.append((t,t+d,f,sp)); s.at[lab[0] if lab else name]=t; t+=d
        s.end=t
    def cur(s,t):
        for a,b,f,sp in s.r:
            if t<b: return f,max(0,min(f.n-1,int((t-a)*30*sp+1e-6)))
        a,b,f,sp=s.r[-1]; return f,f.n-1
    def img(s,t): f,i=s.cur(t); return f.img(i)
    def pen(s,t): f,i=s.cur(t); return f.pen(i)
    def track(s,only=lambda n:True):
        o=[]; 
        for k in range(int(s.r[0][0]*60),int(s.end*60)):
            t=k/60; p=s.pen(t); o.append((t,p[0],p[1],p[2]>0) if p else (t,*(o[-1][1:3] if o else (0,0)),False))
        return o
class PenPath:
    """the pen between and after the strokes: it glides to the next one instead of jumping, and leaves when there is nothing to write"""
    def __init__(s,seq,end,off=(500,900)):
        n=int(end*30)+2; pos=[None]*n; dn=[0]*n
        for i in range(n):
            t=i/30
            if t>=seq.r[0][0] and t<seq.end:
                p=seq.pen(t)
                if p and p[2]>=0: pos[i]=(p[0],p[1]); dn[i]=p[2]
        idx=[i for i in range(n) if pos[i]]; s.p=[]
        for i in range(n):
            if pos[i]: s.p.append((*pos[i],0. if dn[i]>0 else .7,1.)); continue
            a=max([j for j in idx if j<i],default=None); b=min([j for j in idx if j>i],default=None)
            if b is None: k=io(seg(i,a,a+14)); s.p.append((pos[a][0]+off[0]*k,pos[a][1]+off[1]*k,1+k*4,1-seg(k,.7,1)))
            elif a is None: k=1-io(seg(i,b-14,b)); s.p.append((pos[b][0]+off[0]*k,pos[b][1]+off[1]*k,k*4,1-seg(k,.7,1)))
            else:
                k=io((i-a)/(b-a)); arc=math.sin(math.pi*(i-a)/(b-a))*min(1.,(b-a)/20); s.p.append((lerp(pos[a][0],pos[b][0],k)+arc*150,lerp(pos[a][1],pos[b][1],k)+arc*90,.7+arc*4,1.))
    def at(s,t): x=min(len(s.p)-1.001,max(0,t*30)); i=int(x); f=x-i; A,B=s.p[i],s.p[i+1]; return tuple(lerp(u,v,f) for u,v in zip(A,B))
