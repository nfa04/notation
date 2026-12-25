cd /content
git config --global --add safe.directory '*'
git clone -q --depth 1 -b v0.2.2 https://github.com/nfa04/notation.git &
git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git
wait
export PATH=/content/flutter/bin:$PATH
flutter precache --linux; cd notation; flutter pub get
echo FL_DONE $?
while ! grep -q APT_DONE /content/apt.log; do sleep 2; done
flutter build linux --debug
echo BUILD_DONE $?
