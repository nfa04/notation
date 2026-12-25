import sys,os,shutil,glob; os.chdir('/content/ace'); sys.path.insert(0,'/content/ace')
from acestep.handler import AceStepHandler
from acestep.llm_inference import LLMHandler
from acestep.inference import GenerationParams,GenerationConfig,generate_music
d=AceStepHandler(); print(d.initialize_service(project_root='/content/ace',config_path='acestep-v15-turbo',device='cuda')); l=LLMHandler()
os.makedirs('/content/music',exist_ok=True)
J=[('hero',58,100,'C major','warm minimal cinematic instrumental, felt piano motif, soft pizzicato strings, gentle analog pulse, light brushed percussion entering halfway, hopeful build to a bright open ending, clean modern product film score, high fidelity'),
('hero2',58,100,'D major','intimate modern instrumental, muted felt piano ostinato, warm upright bass, finger snaps, airy pads, tasteful electronic drums from the middle, confident uplifting finish, premium technology commercial'),
('short',20,110,'G major','playful minimal instrumental, plucked marimba and muted piano, finger snaps, round bass, crisp light groove from the first second, clever and tidy, modern app commercial, dry clean mix'),
('short2',20,110,'A minor','stylish minimal instrumental groove, muted electric piano stabs, tight sub bass, soft clicks and rim shots, curious and smart, starts immediately, modern commercial'),
('calm',16,80,'E minor','sparse solo felt piano, close microphone, long silences, room tone, quiet and honest, slow, instrumental')]
for n,dur,bpm,key,cap in J:
    for seed in (11,22,33):
        out=f'/content/music/{n}_{seed}.wav'
        if os.path.exists(out): continue
        r=generate_music(d,l,GenerationParams(task_type='text2music',caption=cap,lyrics='[Instrumental]',instrumental=True,bpm=bpm,keyscale=key,timesignature='4',duration=dur,inference_steps=8,thinking=False,use_cot_metas=False,use_cot_caption=False,use_cot_language=False,seed=seed),GenerationConfig(batch_size=1,use_random_seed=False,seeds=[seed],audio_format='wav'),save_dir='/content/music/tmp')
        print(n,seed,r.success,getattr(r,'error',None),flush=True)
        if r.success: shutil.copy(r.audios[0]['path'],out)
print('MUSIC_DONE')
