import 'dart:io';

/// Where the native libraries of the plugins are when the tests run. On Linux the tests are run after `flutter build linux --debug`
/// (with LD_LIBRARY_PATH=build/linux/x64/debug/bundle/lib); on macOS and Windows there is no such bundle, and what `flutter test` itself
/// builds (the native assets: PDFium, SQLite, libsodium) is in build/native_assets/(the system)/. A test that needs a library that is not there
/// is skipped, and the reason is printed once.

/// Whether the debug bundle of a Linux build is there (the plugins with native code of their own, such as ONNX Runtime, are in it).
bool get hasNativeBundle => Platform.isLinux && Directory('build/linux/x64/debug/bundle/lib').existsSync();

bool _told = false;

/// The PDFium library, to give to `Pdfrx.pdfiumModulePath`. The file may not exist: tests that need it say `skip: !pdfiumLibrary().existsSync()`.
File pdfiumLibrary() {
  final candidates = <String>[
    if (Platform.isLinux) ...['build/linux/x64/debug/bundle/lib/libpdfium.so', 'build/native_assets/linux/libpdfium.so'],
    if (Platform.isMacOS) ...['build/native_assets/macos/libpdfium.dylib'],
    if (Platform.isWindows) ...['build/native_assets/windows/pdfium.dll'],
  ];
  for (final c in candidates) {
    if (File(c).existsSync()) return File(c);
  }
  // (as a last try: any file of the native assets folder that is called pdfium, but not its gate library)
  final folder = Directory('build/native_assets/${Platform.operatingSystem}');
  if (folder.existsSync()) {
    for (final f in folder.listSync()) {
      final name = f.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (f is File && name.contains('pdfium') && !name.contains('gate')) return f;
    }
  }
  if (!_told) {
    _told = true;
    stdout.writeln('SKIPPED: the PDFium library is not here (looked for ${candidates.join(', ')} and in build/native_assets/${Platform.operatingSystem}/): '
        'the tests that read or write PDFs are skipped. ${Platform.isLinux ? 'Build the app once: flutter build linux --debug.' : 'They run only where the native assets build gives PDFium.'}');
  }
  return File(candidates.isEmpty ? 'build/native_assets/${Platform.operatingSystem}/libpdfium' : candidates.first);
}
