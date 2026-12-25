"""the hero, 9:16: same timeline and sound as v1_hero, own framing"""
import v1_hero as h; from v1_hero import *
W,H=1080,1920; V={n:Shot('v'+n) for n in('macro','wide','dark')}; BX,BW=60,960
def full(c,im,a=1.): c.drawImageRect(im,skia.Rect.MakeWH(im.width(),im.height()),skia.Rect.MakeWH(W,H),SM,P(WHITE,a))
def slab(c,t,a,b,img,src,by,out_=True):
    i=out(seg(t,a,a+.8)); o=io(seg(t,b-.35,b)) if out_ else 0; k=BW/(src[2]-src[0]); hg=(src[3]-src[1])*k; y=by+(1-i)*160; c.save(); c.translate(-W*1.05*o,0); panel(c,img,skia.Rect.MakeXYWH(BX,y,BW,hg),skia.Rect.MakeLTRB(*src),30,min(1,i*1.6)); return lambda px,py:(BX+(px-src[0])*k,y+(py-src[1])*k),k
def cap(c,t,a,b,lines,y=1425,z=88,color=INK): rise(c,lines,70,y,z,t,a,b,color=color)
def draw(c,t):
    if t<T['wide']: V['macro'].n and full(c,V['macro'].img(t*30),io(seg(t,0,.5))); cap(c,t,1.2,T['wide']-.1,['You write','it down.'],1330,120)
    elif t<T['blank']:
        V['wide'].n and full(c,V['wide'].img((t-T['wide'])*30)); g=skia.Paint(Shader=skia.GradientShader.MakeLinear([skia.Point(0,H*.66),skia.Point(0,H*.80)],[0x00F7EFE2,0xB0F7EFE2])); c.drawRect(skia.Rect.MakeWH(W,H),g); c.drawRect(skia.Rect.MakeWH(W,H),P(PAPER,io(seg(t,T['blank']-1.0,T['blank']-.1)))); cap(c,t,T['wide']+.6,T['blank']-1.0,['Then, usually,','it\u2019s gone.'],1435,100)
    if T['blank']<=t<T['find']: rise(c,['Not here.'],W/2,H*.48,168,t,T['blank']+.12,T['find']-.4,align='c')
    if T['find']<=t<T['check']:
        a,b=T['find'],T['check']; i=(t-a-.7)*30*SPF; op=a+.7+fi['open']/30/SPF
        if t<op+.02: at,k=slab(c,t,a,b+9,q.img(i),(0,0,1080,1200),190); x,y=at(*fi['at']); touch(c,x,y,(i-fi['tap']+3)/20); c.restore()
        else: Z=.93+.07*(t-op)/(b-op); c.save(); c.translate(540,770); c.scale(Z,Z); c.translate(-540,-770); at,k=slab(c,t,a,b,q.img(fi['open']+8+(t-op)*30),(0,405,1040,1270),370); c.restore(); c.restore()
        cap(c,t,a+.15,b-.45,['Type a word. Find','your handwriting.'])
    if T['check']<=t<T['cards']:
        a,b=T['check'],T['cards']; z=io(seg(t,mt.at['x1']-.1,mt.at['x1']+.6))*(1-io(seg(t,mt.at['undo'],mt.at['undo']+.6))); Z=1+.6*z; cx,cy=lerp(609,436,z),lerp(990,1040,z); at,k=slab(c,t,a,b,mt.img(t),(cx-460/Z,cy-450/Z,cx+460/Z,cy+450/Z),310)
        for n,colr in(('ok2',GREEN),('x1',RED),('ok3',GREEN)):
            u=seg(t,mt.at[n],mt.at[n]+.6)
            if 0<u<1: c.drawCircle(*at(*MK[n]),lerp(24,74,out(u)),P(colr,.55*(1-u),Style=skia.Paint.kStroke_Style,StrokeWidth=5*(1-u)+1))
        x,y,l,al=mp.at(t)
        for p,q_ in(('ok2','bad'),('x1','undo')): r_=io(seg(t,mt.at[p]-.28,mt.at[p]+.12))*(1-io(seg(t,mt.at[q_]-.1,mt.at[q_]+.3))); x+=520*r_; y+=170*r_; l+=3*r_
        if t>mt.at['ok3']-.28: r_=io(seg(t,mt.at['ok3']-.28,mt.at['ok3']+.2)); x+=520*r_; y+=170*r_
        penart(c,*at(x,y),.92,l,al*seg(t,a+.2,a+.5)); c.restore(); cap(c,t,a+.15,b-.45,['Every line,','checked.'])
    if T['cards']<=t<T['dark']:
        a,b=T['cards'],T['dark']; m=a+3.6; I0=40; I1=int(ci['make'][-1][0])+2; sp=(I1-I0)/30/3.2
        if t<m: i=min(I1,I0+max(0,t-a-.4)*30*sp); at,k=slab(c,t,a,b+9,cm.img(i),(58,285,1024,1625),45); [touch(c,*at(x,y),(i-f)/22) for f,x,y in ci['make'][1:]]
        else: i=min(172,(t-m)*30*1.1); at,k=slab(c,t,a,b,cr.img(i),(0,520,1080,1420),390); [touch(c,*at(x,y),(i-f)/22) for f,x,y in ci['review'][:5]]
        c.restore(); cap(c,t,a+.15,m-.3,['Draw it once.'],1480); cap(c,t,m+.1,b-.45,['Keep it for good.'])
    if T['dark']<=t<T['end']+.4:
        a=T['dark']; c.drawRect(skia.Rect.MakeWH(W,H),P(0xFF0E0C0B,io(seg(t,a,a+.3)))); V['dark'].n and full(c,V['dark'].img((t-a)*30),io(seg(t,a,a+.45)))
        for s,d,x,y in (('No account.',.3,70,1425),('No ads.',1.35,70+width('No account.  ','Light',88),1425),('Your notes stay yours.',2.3,70,1527)): rise(c,[s],x,y,88,t,a+d,T['end']-.1,color=0xFFF7F5EF)
    if t>=T['end']: endcard(c,W,H,t-T['end'])
if __name__=='__main__':
    if 'look' in sys.argv: render('v1v',W,H,D,draw,only=[1,4,T['wide']+.9,T['wide']+2,T['wide']+3,T['blank']+1,T['find']+2.5,T['check']-1,mt.at['x1']+.7,T['cards']+2.8,T['cards']+7,T['dark']+4,D-.5])
    else:
        render('v1v',W,H,D,draw); import shutil; shutil.copy('/content/out/v1.wav','/content/out/v1v.wav'); sound.join('v1v')
