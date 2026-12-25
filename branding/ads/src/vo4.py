import soundfile as sf,numpy as np
from kokoro import KPipeline
p=KPipeline(lang_code='a',repo_id='hexgrad/Kokoro-82M')
for i,s in enumerate(["Solve a problem, and it checks every line.","Do your maths by hand, and it checks every line."]): 
    a=np.concatenate([a.numpy() for _,_,a in p(s,voice='af_heart',speed=.93)]); sf.write(f'/content/voice4_{i}.wav',a,24000); print(i,s,len(a)/24000)
print('VO4_DONE')
