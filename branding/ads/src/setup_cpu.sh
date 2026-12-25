set -x
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev libjsoncpp-dev liblzma-dev xvfb dbus ffmpeg fonts-inter imagemagick librsvg2-bin libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev lld llvm >/dev/null
cd /content
[ -d flutter ] || git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git
[ -d notation ] || git clone -q --depth 1 -b v0.2.2 https://github.com/nfa04/notation.git
export PATH=/content/flutter/bin:$PATH
git config --global --add safe.directory '*'
cd notation && flutter pub get && flutter build linux --debug
echo SETUP_DONE $?
