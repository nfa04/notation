import sys; from engine import *; import sound
W,H=1080,1920
s=Seq([('find_write',4.0,.35,'w')],.2); A=s.end          # it is written
wr=PenPath(s,A+.6,(700,700)); h=Footage('find_home'); q=Footage('find_search'); info=json.load(open('/content/find.json'))
T1=A+.1; T2=T1+2.2; S0=T2+.1; SP=1.0
def qt(i): return S0+i/30/SP                             # when frame i of the search clip is on screen
HIT=qt(info['typed']); OPEN=qt(info['open']); E=OPEN+2.7; D=E+3.4
BX,BW=60,960; BY=170
def draw(c,t):
    if t<E+.3:
        z=88; y=1425
        rise(c,['You wrote it down.','Somewhere.'],70,y,z,t,.05,T1-.05)
        rise(c,['Three weeks later:','where was that?'],70,y,z,t,T1+.15,S0-.05)
        rise(c,['Type one word.'],70,y,z,t,S0+.15,HIT+.1)
        rise(c,['There.'],70,y,z,t,HIT+.35,OPEN-.1); rise(c,['It reads','your handwriting.'],70,y,z,t,OPEN+.25,E)
        up=lerp(60,0,out(seg(t,0,.7)))
        def shot(img,src,a,dx=0,by=310,f=1.,pad=0):
            k=BW/(src[2]-src[0]); hgt=(src[3]-src[1])*k; c.save(); c.translate(dx,up)
            if f!=1: c.translate(W/2,by+hgt/2); c.scale(f,f); c.translate(-W/2,-by-hgt/2)
            if pad: # more white above the writing
                full=skia.Rect.MakeXYWH(BX,by-pad,BW,hgt+pad); shadow(c,full,30); c.drawRRect(skia.RRect.MakeRectXY(full,30,30),P(WHITE)); c.save(); c.clipRRect(skia.RRect.MakeRectXY(full,30,30),True); c.drawImageRect(img,skia.Rect.MakeLTRB(*src),skia.Rect.MakeXYWH(BX,by,BW,hgt),SM,P(WHITE)); c.restore(); c.drawRRect(skia.RRect.MakeRectXY(full,30,30),P(0xFFD9D8D4,1,Style=skia.Paint.kStroke_Style,StrokeWidth=1.5))
            else: panel(c,img,skia.Rect.MakeXYWH(BX,by,BW,hgt),skia.Rect.MakeLTRB(*src),30,a)
            c.restore(); return k
        if t<T1+.5:
            m=io(seg(t,T1,T1+.5)); k=shot(s.img(t),(20,596,1060,1570),1,-W*1.05*m,310,1.,56); x,y0,l,a=wr.at(t); penart(c,(x-20)*k+BX-W*1.05*m,(y0-596)*k+310+up,.92,l,a)
        if T1<t<S0+.5:
            m=io(seg(t,T1,T1+.5)); o=io(seg(t,S0,S0+.5)); shot(h.img((t-T1)*8),(0,0,1080,1200),1,W*1.05*(1-m)-W*1.05*o,190)
        if S0<t<OPEN+.02:
            m=io(seg(t,S0,S0+.5)); i=(t-S0)*30*SP; k=shot(q.img(i),(0,0,1080,1200),1,W*1.05*(1-m),190); tp=qt(info['tap']); x,y0=info['at']; touch(c,x*k+BX,y0*k+190,seg(t,tp-.1,tp+.5))
        elif t>=OPEN+.02: # close on the note that opened, at the line the app has marked
            u=t-OPEN; shot(q.img(info['open']+8+u*30),(0,425,1040,1270),1,0,400,lerp(1.05,1.0,out(seg(u,0,.7)))+.02*seg(u,.7,3),64)
    if t>=E: endcard(c,W,H,t-E)
ev=[(T1+.02,'whoosh',1),(S0+.02,'whoosh',1)]+[(qt(i),'key',1) for i in info['keys']]+[(HIT+.15,'found',1.1),(qt(info['tap']),'tap',1),(OPEN,'page',1),(E-.12,'whoosh',1),(E+1.05,'logo',1)]
if __name__=='__main__':
    if 'look' in sys.argv: print(dict(A=A,S0=S0,HIT=HIT,OPEN=OPEN,E=E,D=D)); render('v2',W,H,D,draw,only=[.9,A-.3,T1+1.2,S0+.9,HIT-.2,HIT+.7,OPEN-.1,OPEN+.8,E-.2,E+2.6])
    else: render('v2',W,H,D,draw); sound.mix('v2',D,ev,s.track(),music=sys.argv[1] if len(sys.argv)>1 else None); sound.join('v2')
