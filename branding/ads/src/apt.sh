export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev libjsoncpp-dev liblzma-dev xvfb dbus ffmpeg fonts-inter imagemagick librsvg2-bin libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev lld llvm
echo APT_DONE $?
