import soundfile as sf; from faster_whisper import WhisperModel
a,_=sf.read('/content/v1mix.wav',dtype='float32'); s,_=WhisperModel('small.en',device='cpu',compute_type='int8').transcribe(a,beam_size=5)
for x in s: print(f'{x.start:.1f}-{x.end:.1f}',x.text)
print('RB_DONE')
