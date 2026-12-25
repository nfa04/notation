import sys; from engine import *; import sound
W,H=1080,1920; q=.45
s=Seq([('math_l1',2.0,.10,'l1'),('math_l2',1.9,.25,'l2'),('math_l2_mark',1,.0,'ok2'),('math_l3wrong',1.7,.3,'bad'),('math_l3wrong_mark',1,0,'x1'),('math_l3wrong_mark2',1,.75,'x2'),('math_undo',1.6,0,'undo'),('math_l3',1.7,.25,'l3'),('math_l3_mark',1.5,0,'ok3'),('math_l4',1.6,.25,'l4'),('math_l4_mark',1,.7,'ok4')],.35)
E=s.end; D=E+3.4; pen=PenPath(s,E,(700,700)); at=s.at
SRC=(149,540,1069,1440); BX,BY,BW=60,310,960; k=BW/(SRC[2]-SRC[0]); BH=(SRC[3]-SRC[1])*k
def page(c,t):
    # the camera leans towards the line that is being written
    b=io(seg(t,at['x1']-.1,at['x1']+.6))*(1-io(seg(t,at['undo'],at['undo']+.7))); up=lerp(60,0,out(seg(t,0,.7))); f=1; cy=0; Z=1+.62*b; w_=(149+920/2,540+450); cxs=lerp(w_[0],434,b); cys=lerp(w_[1],1040,b); S_=skia.Rect.MakeLTRB(cxs-460/Z,cys-450/Z,cxs+460/Z,cys+450/Z)
    c.save(); c.translate(W/2,BY+BH/2+cy+up); c.scale(f,f); c.translate(-W/2,-(BY+BH/2)); dst=skia.Rect.MakeXYWH(BX,BY,BW,BH); im=s.img(t); panel(c,im,dst,S_,30)
    x,y,l,a=pen.at(t)
    # the hand leaves the page free for a moment when a mark arrives
    for p,q in(('ok2','bad'),('x1','undo'),('ok3','l4')):
        r_=io(seg(t,at[p]-.28,at[p]+.12))*(1-io(seg(t,at[q]-.1,at[q]+.3))); x+=520*r_; y+=170*r_; l+=3*r_
    # a ring around a new mark, so the eye finds it
    for n,colr in(('ok2',GREEN),('x1',RED),('ok3',GREEN),('ok4',GREEN)):
        u=seg(t,at[n],at[n]+.6)
        if 0<u<1 and n in MK: mx,my=(MK[n][0]-S_.left())*k*Z+BX,(MK[n][1]-S_.top())*k*Z+BY; c.drawCircle(mx,my,lerp(24,74,out(u)),P(colr,.55*(1-u),Style=skia.Paint.kStroke_Style,StrokeWidth=5*(1-u)+1))
    penart(c,(x-S_.left())*k*Z+BX,(y-S_.top())*k*Z+BY,.92*(1+.2*b),l,a); c.restore()
MK=json.load(open('/content/marks.json')) if os.path.exists('/content/marks.json') else {}
def draw(c,t):
    if t<E+.3:
        page(c,t); z=88; y=1425
        rise(c,['What if your page','checked your maths?'],70,y,z,t,.05,at['ok2']-.15)
        rise(c,['It does.'],70,y,z,t,at['ok2']+.2,at['x1']-.1)
        rise(c,['It spots the slip','where it happens.'],70,y,z,t,at['x1']+.1,at['undo']+.35)
        rise(c,['Fix it. Carry on.'],70,y,z,t,at['l3']+.35,E+.0)
    if t>=E: endcard(c,W,H,t-E)
ev=[(at['ok2'],'tick',1),(at['x1'],'wrong',1),(at['ok3'],'tick',1),(at['ok4'],'tick',1.1),(E-.12,'whoosh',1),(E+1.05,'logo',1)]+[(at['undo']+i*.06,'key',.6) for i in range(5)]
if __name__=='__main__':
    if 'look' in sys.argv: print({a:round(b,2) for a,b in at.items()},'end',E,'dur',D); render('v3',W,H,D,draw,only=[.6,2.0,at['ok2']+.35,at['x1']-.2,at['x1']+.4,at['x2']+.7,at['l3']+.9,at['ok3']+.2,at['ok4']+.6,E+2.6])
    else:
        render('v3',W,H,D,draw); sound.mix('v3',D,ev,s.track(),music=sys.argv[1] if len(sys.argv)>1 else None); sound.join('v3')
