import json,soundfile as sf,numpy as np,os
from kokoro import KPipeline
L=["You write it down.","And then, usually, it's gone.","Not here.","Type a word, and Notation finds it in your handwriting.","Work through a problem, and it checks every line.","Draw it once, and practise it until you know it.","No account. No ads. Your notes stay yours.","Notation. Write by hand. Find it. Check it. Keep it."]
os.makedirs('/content/voice',exist_ok=True)
for v in('af_heart','bf_emma','bm_george','am_michael'):
    p=KPipeline(lang_code=v[0],repo_id='hexgrad/Kokoro-82M')
    for i,s in enumerate(L): sf.write(f'/content/voice/{v}_{i}.wav',np.concatenate([a.numpy() if hasattr(a,'numpy') else a for _,_,a in p(s,voice=v,speed=.93)]),24000)
from faster_whisper import WhisperModel
m=WhisperModel('small.en',device='cpu',compute_type='int8'); r={}
for v in('af_heart','bf_emma','bm_george','am_michael'):
    for i,s in enumerate(L):
        seg,_=m.transcribe(f'/content/voice/{v}_{i}.wav'); r[f'{v}_{i}']=' '.join(x.text.strip() for x in seg); print(v,i,'|',r[f'{v}_{i}'],flush=True)
print('VOICES_DONE')
