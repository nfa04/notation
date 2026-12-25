import sys; from engine import *; import sound
W,H=1080,1920
s=Seq([('cards_draw',3.6,.25,'d'),('cards_lasso',2.0,.0,'l')],.2); A=s.end; pen=PenPath(s,A+.6,(700,700)); at=s.at
m=Footage('cards_make'); r=Footage('cards_review'); info=json.load(open('/content/cards.json'))
M0=A+.05; MS=1.15; I0=40; I1=int(info['make'][-1][0])+2; M1=M0+(I1-I0)/30/MS+.15; RS=1.25; R1=M1+182/30/RS; E=R1+.1; D=E+3.4
BX,BW,BY=60,960,310
def fi(t): return min(I1,I0+(t-M0)*30*MS)
def draw(c,t):
    if t<E+.3:
        z=88; y=1425; up=lerp(60,0,out(seg(t,0,.7)))
        rise(c,['Draw it once.'],70,y,z,t,.05,at['l']-.05); rise(c,['Circle it.'],70,y,z,t,at['l']+.12,M0-.2)
        rise(c,['Cover what matters.'],70,y+55,z,t,M0+.15,M1-.1); rise(c,['Now quiz yourself','until it sticks.'],70,y,z,t,M1+.35,E)
        def shot(img,src,dx=0,by=BY):
            k=BW/(src[2]-src[0]); hgt=(src[3]-src[1])*k; c.save(); c.translate(dx,up); panel(c,img,skia.Rect.MakeXYWH(BX,by,BW,hgt),skia.Rect.MakeLTRB(*src),30); c.restore(); return k
        if t<M0:
            z_=io(seg(t,0,.01)); src=(100,440,1060,1300); k=shot(s.img(t),src,0,310); x,y0,l,a=pen.at(t); penart(c,(x-src[0])*k+BX,(y0-src[1])*k+310+up,.92,l,a)
        elif t<M1+.45:
            o=io(seg(t,M1,M1+.45)); i=fi(t); src=(58,285,1024,1625); k=shot(m.img(i),src,-W*1.05*o,45)
            for f,x,y0 in info['make'][1:]: touch(c,(x-src[0])*k+BX,(y0-src[1])*k+45,(i-f)/22)
        if t>M1:
            o=io(seg(t,M1,M1+.45)); i=(t-M1)*30*RS; src=(0,520,1080,1420); k=shot(r.img(min(i,172)),src,W*1.05*(1-o),390)
            for f,x,y0 in info['review'][:5]: touch(c,(x-src[0])*k+BX,(y0-src[1])*k+390,(i-f)/22)
    if t>=E: endcard(c,W,H,t-E)
ev=[(M1+.02,'whoosh',1),(E-.12,'whoosh',1),(E+1.05,'logo',1)]+[(M0+(f-I0)/30/MS,'tap',1) for f,_,_ in info['make'][1:]]+[(M1+f/30/RS,'page' if j%2==0 else 'tick',1) for j,(f,_,_) in enumerate(info['review'][:5])]
if __name__=='__main__':
    if 'look' in sys.argv: print(dict(at=at,A=A,M1=M1,R1=R1,D=D)); render('v4',W,H,D,draw,only=[1.2,at['l']-.2,A-.1,lerp(M0,M1,.3),lerp(M0,M1,.65),M1-.2,lerp(M1,R1,.12),lerp(M1,R1,.4),R1-.3,E+2.6])
    else: render('v4',W,H,D,draw); sound.mix('v4',D,ev,s.track(),music=sys.argv[1] if len(sys.argv)>1 else None); sound.join('v4')
