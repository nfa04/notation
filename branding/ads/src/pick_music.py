"""measures the candidates (I cannot hear): tempo, how steady the beat is, silence, clipping, noise-like stretches, vocals-like energy, where it opens up"""
import librosa,numpy as np,glob,os
for f in sorted(glob.glob('/content/music/*.wav')):
    y,sr=librosa.load(f,sr=22050,mono=True); o=librosa.onset.onset_strength(y=y,sr=sr); tempo,b=librosa.beat.beat_track(onset_envelope=o,sr=sr); bt=librosa.frames_to_time(b,sr=sr); ib=np.diff(bt)
    r=librosa.feature.rms(y=y)[0]; T=librosa.times_like(r,sr=sr); fl=librosa.feature.spectral_flatness(y=y)[0]; sec=[r[(T>=i)&(T<i+len(y)/sr/6)].mean() for i in np.arange(6)*len(y)/sr/6]
    print(f"{os.path.basename(f):14s} bpm {float(np.atleast_1d(tempo)[0]):5.1f} jitter {ib.std()/ib.mean() if len(ib)>2 else 9:.3f} silent {(r<.004).mean():.2f} clip {(abs(y)>.995).mean():.5f} flat {np.median(fl):.4f} cent {librosa.feature.spectral_centroid(y=y,sr=sr).mean():5.0f} level {' '.join(f'{x:.2f}' for x in sec)} first {bt[0] if len(bt) else -1:.2f}")
