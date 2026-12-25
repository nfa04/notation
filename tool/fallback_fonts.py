# Makes web/fallback_fonts/: the fonts the web engine of Flutter would fetch from fonts.gstatic.com (a Noto font for characters the
# app's own fonts lack, and Roboto when the build does not bring it), so that the web version does not contact Google.
# web/flutter_bootstrap.js names the folder.
#   python3 tool/fallback_fonts.py [the Flutter SDK]    after an upgrade of Flutter: downloads what is new, removes what is no longer asked for
#   python3 tool/fallback_fonts.py --check build/web    are the files this build asks for in it? (CI)
import os, re, shutil, sys, urllib.request
from concurrent.futures import ThreadPoolExecutor

FONT = re.compile(r'[a-z0-9]+/v\d+/[\w.-]+\.(?:woff2|ttf|otf)')
FOLDER = 'web/fallback_fonts'


def wanted(paths):
    found = set()
    for p in paths:
        with open(p, encoding='utf-8') as f:
            found.update(FONT.findall(f.read()))
    # (724 Noto files and Roboto in Flutter 3.47; far fewer means that the engine writes them down in another way now)
    if len(found) < 500 or not any(f.startswith('roboto/') for f in found):
        sys.exit(f'only {len(found)} font files found in {", ".join(paths)}: the list has another form now, adapt tool/fallback_fonts.py')
    return found


def check(build):
    missing = sorted(f for f in wanted([f'{build}/main.dart.js']) if not os.path.isfile(f'{build}/fallback_fonts/{f}'))
    if missing:
        sys.exit(f'{len(missing)} fonts are not in the build (run tool/fallback_fonts.py), for example {missing[0]}')
    with open(f'{build}/flutter_bootstrap.js', encoding='utf-8') as f:
        if "fontFallbackBaseUrl: new URL('fallback_fonts/', document.baseURI).href" not in f.read():
            sys.exit('flutter_bootstrap.js does not name fallback_fonts/: the page would fetch its fonts from Google')
    print('every font the engine can ask for is in the build')


def fetch(font):
    target = f'{FOLDER}/{font}'
    if os.path.isfile(target):
        return
    request = urllib.request.Request(f'https://fonts.gstatic.com/s/{font}', headers={'User-Agent': 'font-script'})
    with urllib.request.urlopen(request, timeout=60) as answer:
        data = answer.read()
    os.makedirs(os.path.dirname(target), exist_ok=True)
    with open(target, 'wb') as f:
        f.write(data)


def update(sdk):
    engine = f'{sdk}/engine/src/flutter/lib/web_ui/lib/src/engine'
    fonts = wanted([f'{engine}/font_fallback_data.dart', f'{engine}/canvaskit/fonts.dart', f'{engine}/skwasm/skwasm_impl/font_collection.dart'])
    with ThreadPoolExecutor(8) as pool:
        list(pool.map(fetch, sorted(fonts)))
    for folder, _, files in os.walk(FOLDER, topdown=False):
        for name in files:
            path = os.path.join(folder, name)
            if os.path.relpath(path, FOLDER).replace(os.sep, '/') not in fonts:
                os.remove(path)
        if not os.listdir(folder):
            os.rmdir(folder)
    print(f'{len(fonts)} fonts in {FOLDER}')


if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == '--check':
        check(sys.argv[2])
    else:
        flutter = shutil.which('flutter')
        if len(sys.argv) < 2 and not flutter:
            sys.exit('name the folder of the Flutter SDK')
        update(sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.dirname(os.path.realpath(flutter))))
