import sys; from engine import *; import sound
W,H=1920,1080
# typography only: a form about you that stays empty
R=[('Name',2.0),('Email',2.6),('School',3.2),('What you wrote today',3.8)]; T1=6.4; E=11.4; D=E+3.6
def draw(c,t):
    if t<T1+.6:
        o=1-io(seg(t,T1,T1+.45)); rise(c,['What we know about you'],220,236,84,t,.25,T1)
        for i,(n,a) in enumerate(R):
            y=430+i*132; k=io(seg(t,a-.55,a+.1)); 
            if k>0: c.drawLine(220,y+34,220+1480*k,y+34,P(0xFFD2D1CC,o,StrokeWidth=1.6)); text(c,n,220,y,40,'Regular',MUTE,out(seg(t,a-.3,a+.2))*o)
            if t>a+.35: 
                b=(t*1.9)%1<.55
                if b and t<R[i+1][1]+.1 if i<3 else b and t<T1-.4: c.drawRect(skia.Rect.MakeXYWH(900,y-38,3,48),P(INK,o))
    L=[('No account.',T1+.75),('No ads.',T1+1.75),('No tracking.',T1+2.75)]
    for i,(s,a) in enumerate(L): rise(c,[s],220,400+i*172,150,t,a,E-.15)
    if t>=E: endcard(c,W,H,t-E,'Your notes stay yours.')
ev=[(a-.4,'page',.5) for _,a in R]+[(T1+.75+i,'tap',1.1) for i in range(3)]+[(E+1.05,'logo',1)]
if __name__=='__main__':
    if 'look' in sys.argv: render('v5',W,H,D,draw,only=[1.0,2.4,3.5,5.4,T1+1.2,T1+2.2,T1+3.6,E+1.3,E+3])
    else: render('v5',W,H,D,draw); sound.mix('v5',D,ev,music=sys.argv[1] if len(sys.argv)>1 else None,mgain=.8); sound.join('v5')
