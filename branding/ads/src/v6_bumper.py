import sys; from engine import *; import sound
W,H,D=1920,1080,6.
def draw(c,t):
    # one stroke crosses the frame, becomes the N, and the pen takes its place
    k=io(seg(t,.15,2.5)); z=lerp(1.9,1,io(seg(t,.55,2.6))); 
    c.save(); c.translate(W/2,H*.415); c.scale(z,z); ox=lerp(-20,0,k); c.translate(ox,lerp(70,0,io(seg(t,.55,2.6)))); mark(c,0,0,430,seg(t,.1,3.0),tile=True); c.restore()
    rise(c,['Notation'],W/2,H*.755,112,t,2.75,align='c'); rise(c,['Write by hand. Find it, check it, keep it.'],W/2,H*.835,40,t,3.05,w='Regular',color=MUTE,align='c')
    text(c,'Free and open source   ·   notation.noelaeby.me',W/2,H*.925,30,'Medium',INK,io(seg(t,3.6,4.1)),'c')
tr=[]
for i in range(int(3*60)):
    t=i/60; u=seg(t,.1,3.0); a1,a2=io(seg(u,.04,.30)),io(seg(u,.30,.62)); tr.append((t,a2*1500,-a1*1700+a2*1100,0<a1 and a2<1))
if __name__=='__main__':
    if 'look' in sys.argv: render('v6',W,H,D,draw,only=[.3,.7,1.2,1.7,2.2,2.6,3.0,3.6,5.5])
    else: render('v6',W,H,D,draw); sound.mix('v6',D,[(2.02,'tap',1.2),(2.75,'logo',1.6)],tr,music=sys.argv[1] if len(sys.argv)>1 else None,mgain=.5); sound.join('v6')
