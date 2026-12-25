import sys; from faster_whisper import WhisperModel
m=WhisperModel('small.en',device='cpu',compute_type='int8')
for f in sys.argv[1:]:
    s,_=m.transcribe(f,beam_size=5); print(f); [print(f'{x.start:.1f}-{x.end:.1f}',x.text) for x in s]
print('RB_DONE')
