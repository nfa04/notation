#!/usr/bin/env python3
"""Downloads the model files of the nightly integration tests (.github/workflows/nightly.yml) into folders of the layout the tests read.

    python3 tool/ci_fetch_models.py <destination folder>

Every file comes from the commit that lib/llm/model_pins_data.dart pins and has to have the SHA-256 that is written there; a file that is
already in the destination with the right SHA-256 is not downloaded again (the workflow keeps the folder in a cache). Folders made:

    llm/      model_int8.onnx, tokenizer.json                              integration_test/llm_onnx_test.dart       (Qwen3-0.6B)
    whisper/  encoder.onnx, decoder.onnx, tokenizer.json, config.json      integration_test/whisper_onnx_test.dart   (Whisper base)
    qwen35/   model_q4.onnx, model_q4.onnx_data, tokenizer.json            integration_test/qwen35_onnx_test.dart    (Qwen3.5-0.8B, text)

Not here, on purpose: GLM-OCR and TexTeller (their files are made by scripts of tool/ and the tests also read benchmark data that is not in the
repository), the 2B and larger Qwen models (over 2 GB). The names are the ones the app gives the files (see WhisperSpec, LlmService).
"""
import hashlib, os, re, sys, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
PINS = os.path.join(HERE, '..', 'lib', 'llm', 'model_pins_data.dart')

# folder -> (repository, [(path in the repository, name in the folder)])
WANTED = {
    'llm': ('onnx-community/Qwen3-0.6B-ONNX', [('onnx/model_int8.onnx', 'model_int8.onnx'), ('tokenizer.json', 'tokenizer.json')]),
    'whisper': ('onnx-community/whisper-base', [
        ('onnx/encoder_model.onnx', 'encoder.onnx'),
        ('onnx/decoder_model_merged_int8.onnx', 'decoder.onnx'),
        ('tokenizer.json', 'tokenizer.json'),
        ('config.json', 'config.json'),
    ]),
    'qwen35': ('onnx-community/Qwen3.5-0.8B-Text-ONNX', [
        ('onnx/model_q4.onnx', 'model_q4.onnx'),
        ('onnx/model_q4.onnx_data', 'model_q4.onnx_data'),
        ('tokenizer.json', 'tokenizer.json'),
    ]),
}


def pins():
    """repository -> (revision, {path: sha256}) read from the generated Dart file."""
    text = open(PINS, encoding='utf-8').read()
    out = {}
    for m in re.finditer(r"^  '([^']+)': \(revision: '([0-9a-f]{40})', files: \{\n(.*?)^  \}\),", text, re.M | re.S):
        files = dict(re.findall(r"'([^']+)': '([0-9a-f]{64})'", m.group(3)))
        out[m.group(1)] = (m.group(2), files)
    return out


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest()


def fetch(url, to):
    tmp = to + '.part'
    for attempt in range(1, 5):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent': 'ci-model-fetch'}), timeout=120) as r, open(tmp, 'wb') as f:
                while True:
                    block = r.read(1 << 20)
                    if not block:
                        break
                    f.write(block)
            os.replace(tmp, to)
            return
        except Exception as e:  # the hub sometimes resets a long download: try again
            print(f'  attempt {attempt} failed: {e}', flush=True)
    raise SystemExit(f'could not download {url}')


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    dest = sys.argv[1]
    known = pins()
    for folder, (repo, files) in WANTED.items():
        revision, sums = known[repo]
        os.makedirs(os.path.join(dest, folder), exist_ok=True)
        for path, name in files:
            want = sums[path]
            to = os.path.join(dest, folder, name)
            if os.path.exists(to) and sha256(to) == want:
                print(f'{folder}/{name}: already here', flush=True)
                continue
            print(f'{folder}/{name}: downloading from {repo}@{revision[:8]}', flush=True)
            fetch(f'https://huggingface.co/{repo}/resolve/{revision}/{path}', to)
            got = sha256(to)
            if got != want:
                os.remove(to)
                raise SystemExit(f'{folder}/{name}: SHA-256 is {got}, the pin says {want}')


if __name__ == '__main__':
    main()
