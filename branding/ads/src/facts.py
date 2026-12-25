"""what happened when in the filmed clips: taps from the track, typing and the opened note from the pictures, marks by their colour"""
import json,numpy as np,os; from engine import Footage,C
def taps(n):
    f=Footage(n); o=[]; prev=False
    for i,r in enumerate(f.track):
        on=r[0] is not None and r[2]<0
        if prev and not on: q=f.track[i-1]; o.append((i,q[0]*f.dpr,q[1]*f.dpr))
        prev=on
    return f,o
def ch(f,box): x0,y0,x1,y1=box; a=np.asarray(f.a[:,y0:y1:3,x0:x1:3,:3]).astype(int); return np.abs(np.diff(a,axis=0)).mean((1,2,3))
if os.path.exists(C+'find_search.json'):
    f,tp=taps('find_search'); print('taps',tp); t=tp[0] if tp else (f.n-50,540,700); d=ch(f,(0,0,1080,1500)); k0=10; keys=[k0+3*i for i in range(len('thylakoid'))]; typed=k0+27
    op=int(t[0]+np.argmax(d[int(t[0]):])+1); json.dump(dict(keys=keys,typed=typed,tap=t[0],at=[t[1],t[2]],open=op),open('/content/find.json','w')); print(open('/content/find.json').read(),f.n)
if os.path.exists(C+'cards_review.json'): 
    a,b=taps('cards_make'),taps('cards_review'); json.dump(dict(make=a[1],review=b[1]),open('/content/cards.json','w')); print('make',a[0].n,a[1],'review',b[0].n,b[1])
if os.path.exists(C+'math_l4_mark.json'):
    M={}
    for n,clip,col in(('ok2','math_l2_mark','g'),('x1','math_l3wrong_mark','r'),('ok3','math_l3_mark','g'),('ok4','math_l4_mark','g')):
        f=Footage(clip); a=np.asarray(f.a[f.n-1]).astype(int)[560:1500,150:1050]; g=(a[...,1]>a[...,0]+50)&(a[...,1]>a[...,2]+50) if col=='g' else (a[...,0]>a[...,1]+90)&(a[...,0]>a[...,2]+90); ys,xs=np.nonzero(g)
        if len(ys): 
            y=np.percentile(ys,97); w=ys>y-60; M[n]=[float(xs[w].mean()+150),float(ys[w].mean()+560)]
    json.dump(M,open('/content/marks.json','w')); print('marks',M)
