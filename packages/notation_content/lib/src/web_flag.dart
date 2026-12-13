/// Whether this runs in a browser (compiled to JavaScript or Wasm), like Flutter's `kIsWeb`: both compilers define the JS utility
/// library, the Dart VM does not.
const bool kIsWeb = bool.fromEnvironment('dart.library.js_util');
