import sys; from engine import *; import sound
W,H=1920,1080; VO=os.environ.get('VO','af_heart'); 
import soundfile as sf
def vl(i): f=sf.info(f'/content/voice/{VO}_{i}.wav'); return f.duration
class Shot:
    """a rendered 3D shot, read from its frames"""
    def __init__(s,n): s.d=f'/content/r3/{n}/'; s.n=len(os.listdir(s.d)) if os.path.isdir(s.d) else 0; s.c={}
    def img(s,i):
        i=max(1,min(s.n,int(i)+1)); 
        if i not in s.c: s.c={i:skia.Image.open(f'{s.d}{i:04d}.jpg')}
        return s.c[i]
S3={n:Shot(n) for n in('macro','wide','sketch','dark')}
def full(c,im,a=1.,z=1.,dx=0,dy=0): c.save(); c.translate(W/2+dx,H/2+dy); c.scale(z,z); c.drawImageRect(im,skia.Rect.MakeWH(im.width(),im.height()),skia.Rect.MakeXYWH(-W/2,-H/2,W,H),SM,P(WHITE,a)); c.restore()
B=.6                                                   # a beat at 100 bpm; every cut is on one
T=dict(macro=0,wide=9*B,blank=16*B,find=20*B,check=36*B,cards=53*B,dark=69*B,end=80*B); D=T['end']+5.2
q=Footage('find_search'); fi=json.load(open('/content/find.json')); ci=json.load(open('/content/cards.json')); cm=Footage('cards_make'); cr=Footage('cards_review')
MK=json.load(open('/content/marks.json'))
mt=Seq([('math_l1',2.6,.0,'l1'),('math_l2',2.4,.15,'l2'),('math_l2_mark',1.2,.0,'ok2'),('math_l3wrong',2.0,.2,'bad'),('math_l3wrong_mark',1,0,'x1'),('math_l3wrong_mark2',1,.35,'x2'),('math_undo',2,0,'undo'),('math_l3',2.0,.15,'l3'),('math_l3_mark',2,0,'ok3')],T['check']+.35); mp=PenPath(mt,T['cards']+1,(600,600))
def slab(c,t,a,b,img,src,h=900,x=1010,side=1):
    """the filmed screen on the right, words on the left; in from below, out to the left"""
    i=out(seg(t,a,a+.8)); o=io(seg(t,b-.35,b)); w=(src[2]-src[0])*h/(src[3]-src[1]); y=(H-h)/2; dst=skia.Rect.MakeXYWH(x,y+(1-i)*140,w,h); c.save(); c.translate(-W*o,0); panel(c,img,dst,skia.Rect.MakeLTRB(*src),26,min(1,i*1.6)); k=h/(src[3]-src[1]); return lambda px,py:(x+(px-src[0])*k,dst.top()+(py-src[1])*k),k
def words(c,t,a,b,big,small,color=INK): rise(c,big,150,470-(len(big)-1)*52,104,t,a+.15,b-.45,color=color); rise(c,small,154,470+(len(big)-1)*66+92,36,t,a+.75,b-.45,w='Regular',color=MUTE,lead=1.4)
SPF=.6 # the search is typed at the pace of a person
def draw(c,t):
    if S3['macro'].n and t<T['wide']: full(c,S3['macro'].img(t*30),io(seg(t,0,.5)))
    elif S3['wide'].n and t<T['blank']: full(c,S3['wide'].img((t-T['wide'])*30)); 
    if T['wide']-0<=t<T['blank']+.01:
        a=io(seg(t,T['blank']-1.1,T['blank']-.1)); c.drawRect(skia.Rect.MakeWH(W,H),P(PAPER,a))
    if S3['macro'].n and t<T['blank']-.2:
        g=.0+io(seg(t,.8,1.4))*(1-io(seg(t,T['blank']-1.0,T['blank']-.3))); sh=skia.Paint(Shader=skia.GradientShader.MakeLinear([skia.Point(0,H*.55),skia.Point(0,H*.9)],[0x00FBFAF7,0xF2FBFAF7])); sh.setAlphaf(g); c.drawRect(skia.Rect.MakeWH(W,H),sh)
        rise(c,['You write it down.'],150,H-120,104,t,1.2,T['wide']-.1); rise(c,['Then, usually, it\u2019s gone.'],150,H-120,104,t,T['wide']+.6,T['blank']-1.0)
    if T['blank']<=t<T['find']: rise(c,['Not here.'],W/2,H/2+56,170,t,T['blank']+.12,T['find']-.4,align='c')
    if T['find']<=t<T['check']:
        a,b=T['find'],T['check']; i=(t-a-.7)*30*SPF; op=a+.7+fi['open']/30/SPF
        if t<op+.02: at,k=slab(c,t,a,b+9,q.img(i),(0,0,1080,1200),930,1000); x,y=at(*fi['at']); touch(c,x,y,(i-fi['tap']+3)/20); c.restore()
        else: u=t-op; Z=1+.13*(u/(b-op)); c.save(); c.translate(700,540); c.scale(Z,Z); c.translate(-700,-540); at,k=slab(c,t,a,b,q.img(fi['open']+8+u*30),(0,405,1040,1270),700,880); c.restore(); c.restore()
        words(c,t,a,b,['Type a word.','Find your','handwriting.'],['Search reads what you','wrote by hand.'])
    if T['check']<=t<T['cards']:
        a,b=T['check'],T['cards']; z=io(seg(t,mt.at['x1']-.1,mt.at['x1']+.6))*(1-io(seg(t,mt.at['undo'],mt.at['undo']+.6))); Z=1+.6*z; cx,cy=lerp(609,436,z),lerp(990,1040,z); at,k=slab(c,t,a,b,mt.img(t),(cx-460/Z,cy-450/Z,cx+460/Z,cy+450/Z),860,900)
        for n,colr in(('ok2',GREEN),('x1',RED),('ok3',GREEN)):
            u=seg(t,mt.at[n],mt.at[n]+.6)
            if 0<u<1 and n in MK: c.drawCircle(*at(*MK[n]),lerp(20,64,out(u)),P(colr,.55*(1-u),Style=skia.Paint.kStroke_Style,StrokeWidth=5*(1-u)+1))
        x,y,l,al=mp.at(t)
        for p,q_ in(('ok2','bad'),('x1','undo')): r_=io(seg(t,mt.at[p]-.28,mt.at[p]+.12))*(1-io(seg(t,mt.at[q_]-.1,mt.at[q_]+.3))); x+=480*r_; y+=260*r_; l+=3*r_
        if t>mt.at['ok3']-.28: r_=io(seg(t,mt.at['ok3']-.28,mt.at['ok3']+.2)); x+=480*r_; y+=300*r_
        penart(c,*at(x,y),.8,l,al*seg(t,a+.2,a+.5)); c.restore(); words(c,t,a,b,['Every line,','checked.'],['It spots the slip on the','line where it happens.'])
    if T['cards']<=t<T['dark']:
        a,b=T['cards'],T['dark']; m=a+3.6; I0=40; I1=int(ci['make'][-1][0])+2; sp=(I1-I0)/30/3.2
        if t<m: i=min(I1,I0+max(0,t-a-.4)*30*sp); at,k=slab(c,t,a,b+9,cm.img(i),(58,285,1024,1625),960,1100); [touch(c,*at(x,y),(i-f)/22) for f,x,y in ci['make'][1:]]
        else: i=min(172,(t-m)*30*1.1); at,k=slab(c,t,a,b,cr.img(i),(0,520,1080,1420),740,910); [touch(c,*at(x,y),(i-f)/22) for f,x,y in ci['review'][:5]]
        c.restore(); words(c,t,a,b,['Draw it once.','Keep it','for good.'],['Cover parts of a drawing.','Practise them as flashcards.'])
    if T['dark']<=t<T['end']+.4:
        a=T['dark']; S3['dark'].n and full(c,S3['dark'].img((t-a)*30),io(seg(t,a,a+.45))); g=io(seg(t,a+.2,a+.9)); sh=skia.Paint(Shader=skia.GradientShader.MakeLinear([skia.Point(0,H*.45),skia.Point(0,H)],[0x00000000,0xB0000000])); sh.setAlphaf(g); c.drawRect(skia.Rect.MakeWH(W,H),sh)
        for i,(s,d) in enumerate((('No account.',.3),('No ads.',1.35),('Your notes stay yours.',2.3))): 
            x=150+[0,470,800][i]; rise(c,[s],x,H-120,76,t,a+d,T['end']-.1,color=0xFFF7F5EF)
    if t>=T['end']: endcard(c,W,H,t-T['end'])
vo=[(1.3,0),(T['wide']+.7,1),(T['blank']+.3,2),(T['find']+.5,3),(T['check']+.95,4),(T['cards']+.5,5),(T['dark']+.35,6),(T['end']+.9,7)]
sp=SPF; ev=[(T['find']+.0,'whoosh',.8),(T['check'],'whoosh',.8),(T['cards'],'whoosh',.8)]+[(T['find']+.7+i/30/sp,'key',.9) for i in fi['keys']]+[(T['find']+.8+fi['typed']/30/sp,'found',.9),(T['find']+.7+fi['tap']/30/sp,'tap',.8),(mt.at['ok2'],'tick',.8),(mt.at['x1'],'wrong',.8),(mt.at['ok3'],'tick',.8)]+[(T['cards']+.4+(f-40)/30/((ci['make'][-1][0]+2-40)/30/3.2),'tap',.7) for f,_,_ in ci['make'][1:]]+[(T['cards']+3.6+f/30/1.1,'page',.8) for f,_,_ in ci['review'][:5]]+[(T['end']+1.05,'logo',.9)]
def ptrack():
    o=[]; 
    for n,a,b,dt in(('macro',0,T['wide'],0),('wide',T['wide'],T['blank']-.6,0)):
        m=json.load(open('/content/clips/tablet_write0.json')); off=int(json.load(open('/content/shots.json'))[n].get('first',0))
        for k in range(int(a*30),int(b*30)):
            r=m['track'][min(len(m['track'])-1,k-int(a*30)+off)]; o.append((k/30,(r[0] or 0)*2,(r[1] or 0)*2,r[0] is not None and r[2]>0))
    return o+mt.track()
if __name__=='__main__':
    if 'look' in sys.argv: print(T,'mt',mt.end,'D',D,[round(vl(i),1) for i in range(8)]); render('v1',W,H,D,draw,only=[.8,3.5,7,T['blank']+1,T['find']+2,T['find']+5,T['check']-1,T['check']+4,T['check']+7,T['cards']+2.8,T['cards']+7,T['dark']+1,T['dark']+4,T['end']+1.3,D-.5])
    else:
        render('v1',W,H,D,draw)
        V=[(t,f'/content/voice/{VO}_{i}.wav',1.) for t,i in vo]
        for n,v in(('v1',V),('v1_novoice',[])): sound.mix(n,D,ev,ptrack(),music='/content/music/hero2_22.mp3',mgain=.62,voice=v,penlevel=.8,fade=2.2)
        import shutil; shutil.copy('/content/out/v1_mute.mp4','/content/out/v1_novoice_mute.mp4'); sound.join('v1'); sound.join('v1_novoice')
