# jsf 1.2.1, with one change

The copy of [jsf](https://pub.dev/packages/jsf) 1.2.1 from pub.dev (without its example and Dart tests). The only change is
`windows/CMakeLists.txt`: upstream ships an x64 DLL and refuses to build for arm64, here arm64 is compiled from `src/`
with [llvm-mingw](https://github.com/mstorsjo/llvm-mingw) (QuickJS does not compile with MSVC). Drop this copy when
upstream supports arm64.
