#!/usr/bin/env python3
"""Makes the speech that integration_test/whisper_onnx_test.dart listens to: `audio16k.f32`, 16 kHz mono float32, in the folder given.

    python3 tool/ci_make_speech.py <folder with the Whisper files>

The voice is espeak-ng (apt install espeak-ng); the sentence has the two phrases the test looks for. Only the Python standard library is used.
"""
import array, os, subprocess, sys, tempfile, wave

TEXT = 'Today we talk about the mitochondria, the power plant of the cell. After the break we continue with contract law.'


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    with tempfile.TemporaryDirectory() as tmp:
        wav = os.path.join(tmp, 'speech.wav')
        subprocess.run(['espeak-ng', '-v', 'en-us', '-s', '135', '-w', wav, TEXT], check=True)
        with wave.open(wav, 'rb') as w:
            assert w.getsampwidth() == 2 and w.getnchannels() == 1, 'expected 16-bit mono'
            rate = w.getframerate()
            pcm = array.array('h')
            pcm.frombytes(w.readframes(w.getnframes()))
    # linear resampling to 16 kHz
    n = int(len(pcm) * 16000 / rate)
    out = array.array('f')
    for i in range(n):
        pos = i * rate / 16000
        j = int(pos)
        frac = pos - j
        a = pcm[j]
        b = pcm[min(j + 1, len(pcm) - 1)]
        out.append((a + (b - a) * frac) / 32768.0)
    with open(os.path.join(sys.argv[1], 'audio16k.f32'), 'wb') as f:
        out.tofile(f)
    print(f'{n} samples ({n / 16000:.1f} s)')


if __name__ == '__main__':
    main()
