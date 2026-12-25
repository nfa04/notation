import json,os,sys; sys.path.insert(0,'/content')
from hand import write,line
os.makedirs('/content/strokes',exist_ok=True)
def flat(*g): return [s for x in g for s in x]
def save(n,d): json.dump(d,open(f'/content/strokes/{n}.json','w')); print(n,{k:sum(len(s) for s in v) for k,v in d.items()})
X=135; Z=118
wrong=write('2x = 20',X,720,Z,seed=23)
save('math',{
 'l1':write('2(x + 3) = 14',X,400,Z,seed=21),
 'l2':write('2x + 6 = 14',X,560,Z,seed=22),
 'l3wrong':wrong,'undo':wrong,
 'l3':write('2x = 8',X,720,Z,seed=24),
 'l4':write('x = 4',X,880,Z,seed=26)})
import numpy as np, math
rng=np.random.default_rng(5)
def loop(cx,cy,rx,ry,seed=1,wob=.035,over=.12,rot=0,start=-1.9):
    r=np.random.default_rng(seed); n=140; a=np.linspace(0,2*math.pi*(1+over/3),n)+start
    k=1+wob*(np.sin(2*a+r.uniform(0,6))+.6*np.sin(3*a+r.uniform(0,6)))+np.linspace(0,.018,n)
    x,y=rx*k*np.cos(a),ry*k*np.sin(a); c,s=math.cos(rot),math.sin(rot)
    return line(list(zip(cx+x*c-y*s,cy+x*s+y*c)),seed=seed,step=3.2,press=.52)
def arrow(a,b,seed=1,bend=18,head=16):
    a,b=np.array(a,float),np.array(b,float); d=b-a; n=np.array([-d[1],d[0]])/np.hypot(*d); m=(a+b)/2+n*bend
    t=np.linspace(0,1,24)[:,None]; q=(1-t)**2*a+2*t*(1-t)*m+t*t*b; u=(b-m)/np.hypot(*(b-m)); v=np.array([-u[1],u[0]])
    return [line(q,seed,3),line([b-u*head+v*head*.55,b,b-u*head-v*head*.55],seed+1,2.2)]
lec=flat(write('Photosynthesis',70,150,104,seed=31),[line([(72,176),(300,183),(604,174)],3,3,.55)],
 write('Light reactions happen in the',70,262,60,seed=32),write('thylakoid membrane.',70,332,60,seed=33),
 write('Water is split, oxygen leaves.',70,402,60,seed=34))
def leaf(cx,cy,s,seed):
    t=np.linspace(0,1,40); up=[(cx-s+2*s*u,cy-s*.52*math.sin(math.pi*u)**.8) for u in t]; lo=[(cx+s-2*s*u,cy+s*.50*math.sin(math.pi*u)**.8) for u in t]
    out=[line(up+lo,seed,3.2,.55),line([(cx-s*1.28,cy+8),(cx-s,cy),(cx,cy+3),(cx+s*.9,cy-2)],seed+1,3)]
    for i,u in enumerate((-.55,-.2,.15,.5)):
        out+=[line([(cx+u*s,cy),(cx+(u+.2)*s,cy-s*.27)],seed+2+i,3,.4),line([(cx+u*s,cy+2),(cx+(u+.2)*s,cy+s*.26)],seed+7+i,3,.4)]
    return out
sketch=flat(leaf(400,720,150,51),[loop(150,560,38,37,61)],[line([(150+54*math.cos(a),560+54*math.sin(a)),(150+80*math.cos(a),560+80*math.sin(a))],70+i,3,.45) for i,a in enumerate(np.arange(0,6.2,.785))],
 arrow((225,600),(300,655),80),write('light',205,556,50,seed=83),arrow((200,850),(290,780),83,-18),write('H2O',110,890,56,seed=84),
 arrow((545,660),(640,590),86),write('O2',655,585,60,seed=87),arrow((545,775),(640,835),88,-14),write('sugar',650,865,56,seed=89))
cell=flat([loop(270,430,205,250,101,.025),loop(270,430,188,232,102,.025)],[loop(215,380,62,58,103)],[loop(222,386,18,17,104)],
 [loop(335,540,78,84,105)],[loop(380,362,53,30,106,rot=.12),loop(170,560,38,19,107,rot=-.5)],
 [line([(361+k*37-12,360+k*4+d),(361+k*37+12,361+k*4+d)],110+k*3+n,2.4,.3) for k in range(2) for n,d in enumerate((-12,0,12))],[line([(374,362),(386,363)],117,2.4,.3)])
labels=flat([line([(268,366),(400,250),(500,236)],120,3,.4)],write('nucleus',510,250,62,seed=121),[line([(435,371),(465,368),(500,362)],122,3,.4)],write('chloroplast',510,378,54,seed=123),
 [line([(410,545),(460,535),(500,520)],124,3,.4)],write('vacuole',510,540,62,seed=125))
las=loop(400,430,372,310,130,.012,over=.05)
save('cards',{'cell':cell,'labels':labels,'lasso':[las]})
mth=flat(*[write(x,80,170+i*120,96,seed=140+i) for i,x in enumerate(['3x - 7 = 14','3x = 21','x = 7'])])
lib={'n_math':mth,'n_history':flat(write('Causes of 1848',70,140,84,seed=150),*[write(x,90,250+i*85,56,seed=151+i) for i,x in enumerate(['- bad harvests, high prices','- people want a say','- news travels by rail'])]),
 'n_list':flat(*[write(x,90,150+i*90,68,seed=160+i) for i,x in enumerate(['bread','olive oil','lemons','coffee!'])]),
 'n_seminar':flat(write('Seminar questions',70,140,80,seed=170),*[write(x,80,250+i*90,54,seed=171+i) for i,x in enumerate(['Who could vote, and who not?','What changed by 1850?'])]),
 'n_cell':flat(cell,labels)}
small=flat(write('Photosynthesis',60,170,118,seed=31),[line([(62,198),(320,206),(668,194)],3,3,.55)],write('Light reactions happen',60,320,76,seed=36),
 write('in the thylakoid membrane.',60,415,76,seed=37),write('Water is split,',60,510,76,seed=38),write('oxygen leaves.',60,605,76,seed=39))
save('find',{**lib,'write':[[[a,b+240,c] for a,b,c in q] for q in small]}); save('tablet',{**lib,'write':lec,'sketch':sketch})
dn=lambda S,h:[[[a,b+h,c] for a,b,c in q] for q in S]
save('cards',{**lib,'cell':dn(cell,150),'labels':dn(labels,150),'lasso':dn([las],150)})
if __name__=='__main__':
    from hand import draw
    from PIL import Image
    im=Image.new('RGB',(1650,760),'white')
    for i,s in enumerate([lec+sketch,cell+labels+[las],small]): im.paste(draw([[[a*.68,b*.68,c] for a,b,c in q] for q in s],544,750,2.2),(i*552,0))
    im.save('/content/pages.png')

three=[[[a+50,b+18,c] for a,b,c in q] for q in lec]+[[[a+6,b+18,c] for a,b,c in q] for q in sketch]
for n in('desk','phone','tabs'): save(n,{**lib,'write':three})
