from v1_hero import *
V=[(t,f'/content/voice/{VO}_{i}.wav',1.) for t,i in vo]
for n,v in(('v1',V),('v1_novoice',[])): sound.mix(n,D,ev,ptrack(),music='/content/music/hero2_22.mp3',mgain=.62,voice=v,penlevel=.8,fade=2.2)
print('voice ends',[(round(t,1),round(t+vl(i),1)) for t,i in vo],T)
import shutil; sound.join('v1')
import subprocess; subprocess.run('ffmpeg -y -loglevel error -i /content/out/v1.wav -ac 1 -ar 16000 -b:a 96k /content/v1mix.mp3',shell=True); print('MIX_DONE')
