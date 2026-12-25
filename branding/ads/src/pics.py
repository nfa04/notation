import sys; from engine import *; import engine
from hand import write
def surf(W,H,bg=PAPER): s=skia.Surface(W,H); c=s.getCanvas(); c.clear(bg); return s,c
def save(s,n,scale=None): os.makedirs('/content/pics',exist_ok=True); s.makeImageSnapshot().save(f'/content/pics/{n}.png',skia.kPNG); print(n,s.width(),s.height())
def spline(pts,n=60):
    p=np.array(pts,float); p=np.vstack([2*p[0]-p[1],p,2*p[-1]-p[-2]]); o=[]
    for i in range(1,len(p)-2):
        t=np.linspace(0,1,n,endpoint=False)[:,None]; a,b,c_,d=p[i-1],p[i],p[i+1],p[i+2]; o.append(.5*((2*b)+(-a+c_)*t+(2*a-5*b+4*c_-d)*t**2+(-a+3*b-3*c_+d)*t**3))
    return np.vstack(o+[p[-2:-1]])
def ink(c,pts,color=INK):
    """a pen stroke of varying width as one shape: x, y, width"""
    q=spline(pts); path=skia.Path(); d=np.gradient(q[:,:2],axis=0); n=np.stack([-d[:,1],d[:,0]],1); n/=np.hypot(*n.T)[:,None]+1e-9; L=q[:,:2]+n*q[:,2:]/2; R=q[:,:2]-n*q[:,2:]/2
    path.addPoly([skia.Point(*map(float,a)) for a in list(L)+list(R[::-1])],True); pa=P(color); c.drawPath(path,pa)
    for k in(0,-1): c.drawCircle(float(q[k,0]),float(q[k,1]),float(q[k,2])/2,pa)
def strokes(c,st,k,x,y,w=4.2,color=INK):
    for s in st:
        pa=P(color,Style=skia.Paint.kStroke_Style,StrokeCap=skia.Paint.kRound_Cap)
        for a,b in zip(s,s[1:]): pa.setStrokeWidth((a[2]+b[2])/2*w*k*1.25); c.drawLine(a[0]*k+x,a[1]*k+y,b[0]*k+x,b[1]*k+y,pa)
def tick(c,x,y,r,color=GREEN,w=None,cross=False):
    w=w or r*.17; pa=P(color,Style=skia.Paint.kStroke_Style,StrokeWidth=w,StrokeCap=skia.Paint.kRound_Cap,StrokeJoin=skia.Paint.kRound_Join); c.drawCircle(x,y,r-w/2,pa); p=skia.Path()
    if cross: e=r*.33; p.moveTo(x-e,y-e); p.lineTo(x+e,y+e); p.moveTo(x+e,y-e); p.lineTo(x-e,y+e)
    else: p.moveTo(x-r*.40,y+r*.03); p.lineTo(x-r*.11,y+r*.32); p.lineTo(x+r*.42,y-r*.27)
    c.drawPath(p,pa)
def foot(c,W,H,m,s,line='Free and open source',fg=INK,mu=MUTE,dark=False):
    """logo and address on one line"""
    y=H-m; mark(c,m+s*.5,y-s*.5,s,1.,ink=fg,tile=True); text(c,'Notation',m+s*1.35,y-s*.28,s*.62,'Light',fg); text(c,'notation.noelaeby.me',W-m,y-s*.28,s*.36,'Medium',fg,1,'r'); text(c,line,W-m,y-s*.80,s*.33,'Regular',mu,1,'r')
def poster():
    W,H=3508,4961; s,c=surf(W,H); X,Y=W/2,1900
    from scipy.ndimage import gaussian_filter1d as gf
    A=np.radians(np.linspace(192,402,240)); q=np.stack([X-20+600*np.cos(A),Y-640+585*np.sin(A)],1); e=q[-1]; t_=np.linspace(0,1,200)[1:,None]
    q=np.vstack([q,(1-t_)**3*e+3*(1-t_)**2*t_*np.array([X+230,Y+0])+3*(1-t_)*t_**2*np.array([X+10,Y+90])+t_**3*np.array([X+10,Y+640])]); d_=np.r_[0,np.cumsum(np.hypot(*np.diff(q,axis=0).T))]; u=np.linspace(0,d_[-1],900); q=np.stack([np.interp(u,d_,q[:,k]) for k in(0,1)],1)
    q=np.stack([gf(q[:,k],46,mode='nearest') for k in(0,1)],1); v=u/u[-1]; wd=168+92*np.sin(np.pi*v)**2
    n=np.gradient(q,axis=0); n=np.stack([-n[:,1],n[:,0]],1); n/=np.hypot(*n.T)[:,None]; path=skia.Path(); path.addPoly([skia.Point(*map(float,z)) for z in list(q+n*wd[:,None]/2)+list((q-n*wd[:,None]/2)[::-1])],True); c.drawPath(path,P(INK))
    for k in(0,-1): c.drawCircle(float(q[k,0]),float(q[k,1]),float(wd[k])/2,P(INK))
    tick(c,X+10,Y+1130,200); m=300
    text(c,'Ink that answers.',W/2,H-1020,330,'Light',INK,1,'c'); text(c,'Write by hand. Find it, check it, keep it.',W/2,H-830,104,'Regular',MUTE,1,'c'); foot(c,W,H,m,210); save(s,'P2_poster_A3')
def know():
    W,H=2160,2700; s,c=surf(W,H); m=170; text(c,'What we know about you:',m,m+150,150,'Light')
    for i,s_ in enumerate(('Name','Email','School','What you wrote today')): y=900+i*300; text(c,s_,m,y-44,72,'Regular',MUTE); c.drawLine(m,y,W-m,y,P(0xFFD9D8D3,StrokeWidth=3))
    text(c,'No account. No ads. No tracking.',m,H-m-330,72,'Regular',MUTE); foot(c,W,H,m,150); save(s,'P5_what_we_know')
def still(n): return skia.Image.open(f'/content/stills/{n}.png'),json.load(open(f'/content/stills/{n}.json'))
def maths():
    W=H=2160; s,c=surf(W,H); im,j=still('math_l3wrong_mark2'); q=im.width()/1080; m=150
    text(c,'It found the slip.',m,m+130,168,'Light'); text(c,'Notation checks your handwritten working, line by line.',m+4,m+235,55,'Regular',MUTE)
    dst=skia.Rect.MakeXYWH(m,500,W-2*m,1190); shadow(c,dst,48,.17,80,40); c.drawRRect(skia.RRect.MakeRectXY(dst,48,48),P(WHITE)); k=1.72; ox,oy=m+20,500+62; c.drawImageRect(im,crop(im,149,560,1049,1190),skia.Rect.MakeXYWH(ox,oy,900*k,630*k),SM,P(WHITE)); c.drawRRect(skia.RRect.MakeRectXY(dst,48,48),P(0xFFD9D8D4,1,Style=skia.Paint.kStroke_Style,StrokeWidth=3)); mx,my=json.load(open('/content/marks.json'))['x1']; X,Y=(mx-149)*k+ox,(my-560)*k+oy
    c.drawCircle(X,Y,88,P(RED,.9,Style=skia.Paint.kStroke_Style,StrokeWidth=7)); foot(c,W,H,m,130); save(s,'P4_maths')
def crop(im,x0,y0,x1,y1): q=im.width()/1080; return skia.Rect.MakeLTRB(x0*q,y0*q,x1*q,y1*q)
def found():
    W,H=2160,2700; s,c=surf(W,H); m=170; im,j=still('find_search'); text(c,'Try this',m-6,m+190,212,'Light'); text(c,'on paper.',m-6,m+420,212,'Light')
    y=800; w=W-2*m; dst=skia.Rect.MakeXYWH(m,y,w,1080); shadow(c,dst,56,.17,90,46); c.drawRRect(skia.RRect.MakeRectXY(dst,56,56),P(WHITE)); c.save(); c.clipRRect(skia.RRect.MakeRectXY(dst,56,56),True)
    k=w/1010*.965; c.drawImageRect(im,crop(im,20,425,1030,980),skia.Rect.MakeXYWH(m+8,y+96,1010*k,555*k),SM,P(WHITE)); c.restore(); c.drawRRect(skia.RRect.MakeRectXY(dst,56,56),P(0xFFD9D8D4,1,Style=skia.Paint.kStroke_Style,StrokeWidth=3))
    text(c,'Type \u201cthylakoid\u201d. Notation finds it',m,2070,78,'Regular',INK); text(c,'in your own handwriting.',m,2172,78,'Regular',INK); foot(c,W,H,m,150); save(s,'P3_found')
def link():
    W,H=1200,630; K=2; s,c=surf(W*K,H*K); c.scale(K,K); im,j=still('find_search'); m=64
    mark(c,m+34,m+34,68,1.,tile=True); text(c,'Notation',m+88,m+50,42,'Light'); text(c,'Ink that',m-3,300,92,'Light'); text(c,'answers.',m-3,396,92,'Light'); text(c,'Write by hand. Find it, check it, keep it.',m,470,24,'Regular',MUTE); text(c,'Free and open source',m,H-m,22,'Medium',INK)
    x=560; dst=skia.Rect.MakeXYWH(x,122,576,386); shadow(c,dst,24,.17,40,20); c.drawRRect(skia.RRect.MakeRectXY(dst,24,24),P(WHITE)); c.save(); c.clipRRect(skia.RRect.MakeRectXY(dst,24,24),True); k=576/1010*.965; c.drawImageRect(im,crop(im,20,425,1030,980),skia.Rect.MakeXYWH(x+3,160,1010*k,555*k),SM,P(WHITE)); c.restore(); c.drawRRect(skia.RRect.MakeRectXY(dst,24,24),P(0xFFD9D8D4,1,Style=skia.Paint.kStroke_Style,StrokeWidth=1.5)); save(s,'P9_link_2x')
    t=skia.Surface(W,H); t.getCanvas().drawImageRect(s.makeImageSnapshot(),skia.Rect.MakeWH(W,H),skia.SamplingOptions(skia.FilterMode.kLinear,skia.MipmapMode.kLinear)); save(t,'P9_link_1200x630')
def ren(n): return skia.Image.open(f'/content/st/{n}.png')
def base(n):
    im=ren(n); s=skia.Surface(im.width(),im.height()); c=s.getCanvas(); c.drawImage(im,0,0); return s,c,im.width(),im.height()
def lgrad(c,a,b,c0,c1,W,H): c.drawRect(skia.Rect.MakeWH(W,H),skia.Paint(Shader=skia.GradientShader.MakeLinear([skia.Point(*a),skia.Point(*b)],[c0,c1])))
def key():
    s,c,W,H=base('key'); save(s,'P1_key_visual_clean'); text(c,'Ink that answers.',200,470,300,'Light',INK); text(c,'Write by hand. Find it, check it, keep it.',216,640,88,'Regular',0xFF4A4238); mark(c,200+95,H-200-95,190,1.,tile=True); text(c,'Notation',440,H-262,118,'Light',INK); text(c,'notation.noelaeby.me',444,H-186,52,'Medium',0xFF4A4238); save(s,'P1_key_visual')
def macro():
    s,c,W,H=base('p_macro'); m=170; lgrad(c,(0,H*.60),(0,H*.86),0x00FBFAF7,0xFFFBFAF7,W,H); text(c,'Your hand.',m-8,2890,250,'Light'); text(c,'Its memory.',m-8,3170,250,'Light'); foot(c,W,H,m,160); save(s,'P7_macro')
def night():
    s,c,W,H=base('p_dark'); save(s,'P8_night_clean'); text(c,'Good at night, too.',200,420,232,'Light',0xFFF7F3EA); text(c,'Notation has a dark look. Your page stays paper.',212,560,76,'Regular',0xFFB9AFA3); mark(c,W-290,290,190,1.,tile=True); save(s,'P8_night')
def device(c,im,x,y,w,rad,bez,fill=0xFF17181A,src=None):
    src=src or skia.Rect.MakeWH(im.width(),im.height()); h=w*src.height()/src.width(); o=skia.Rect.MakeXYWH(x-bez,y-bez,w+2*bez,h+2*bez); shadow(c,o,rad+bez,.30,90,60); c.drawRRect(skia.RRect.MakeRectXY(o,rad+bez,rad+bez),P(fill)); c.drawRRect(skia.RRect.MakeRectXY(o.makeInset(3,3),rad+bez-3,rad+bez-3),P(0xFF4B4D52,1,Style=skia.Paint.kStroke_Style,StrokeWidth=3))
    d=skia.Rect.MakeXYWH(x,y,w,h); c.save(); c.clipRRect(skia.RRect.MakeRectXY(d,rad,rad),True); c.drawImageRect(im,src,d,skia.SamplingOptions(skia.FilterMode.kLinear,skia.MipmapMode.kLinear)); c.restore(); return h
def three():
    W,H=3840,2160; s,c=surf(W,H); d,_=still('three_desk'); t,_=still('three_tabs'); p,_=still('three_phone')
    text(c,'One note. Every screen.',W/2,330,210,'Light',INK,1,'c'); text(c,'Linux, Windows, macOS, Android, iOS and the web. Free and open source.',W/2,460,70,'Regular',MUTE,1,'c')
    device(c,d,1090,640,1900,18,22); device(c,t,430,800,790,26,40); device(c,p,2890,960,540,56,24)
    mark(c,W/2-250,H-120,110,1.,tile=True); text(c,'notation.noelaeby.me',W/2-160,H-100,60,'Medium',INK); save(s,'P6_three_screens')
if __name__=='__main__':
    for n in sys.argv[1:]: globals()[n]()
