cd /content; apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq libxi6 libxxf86vm1 libxfixes3 libxrender1 libgl1 libxkbcommon0 libsm6 ffmpeg >/dev/null 2>&1
curl -sSfL https://download.blender.org/release/Blender4.5/ | grep -o 'blender-4.5.[0-9]*-linux-x64.tar.xz' | sort -uV | tail -1 > bv
curl -sSfLO https://download.blender.org/release/Blender4.5/$(cat bv); mkdir -p blender; tar xf $(cat bv) -C blender --strip-components=1
./blender/blender --version | head -1; echo BLENDER_DONE $?
